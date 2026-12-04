import iRingCore
import AppKit
import Combine
import ServiceManagement
import SwiftUI

// MARK: - Onboarding Window Presentation Mode

public enum OnboardingWindowPresentationMode: Equatable, Sendable {
    case centeredStartCard
    case floatingCoachCapsule
    case centeredFinaleCard

    public var preferredSize: CGSize {
        switch self {
        case .centeredStartCard:
            return CGSize(width: 528, height: 422)
        case .floatingCoachCapsule:
            return CGSize(width: 676, height: 174)
        case .centeredFinaleCard:
            return CGSize(width: 508, height: 376)
        }
    }
}

// MARK: - Design Tokens (Absorbed Apple Action Discipline + Linear Dark Ladder)

private enum OnboardingCraftTokens {
    static func accentBlue(dark: Bool) -> Color {
        dark
            ? Color(red: 0.16, green: 0.59, blue: 1.0)     // #2997FF
            : Color(red: 0.0, green: 0.40, blue: 0.80)     // #0066CC
    }

    static func successGreen(dark: Bool) -> Color {
        dark
            ? Color(red: 0.19, green: 0.82, blue: 0.35)    // #30D158
            : Color(red: 0.15, green: 0.65, blue: 0.27)    // #27A644
    }

    static func shellSurface(dark: Bool) -> Color {
        dark
            ? Color(red: 0.047, green: 0.055, blue: 0.071) // #0C0E12
            : Color(red: 0.965, green: 0.969, blue: 0.976) // #F6F7F9
    }

    static func recessedStage(dark: Bool) -> Color {
        dark
            ? Color(red: 0.027, green: 0.031, blue: 0.043) // #07080B
            : Color(red: 0.925, green: 0.933, blue: 0.949)
    }

    static func cardSurface(dark: Bool) -> Color {
        dark
            ? Color(red: 0.086, green: 0.098, blue: 0.125) // #161920
            : Color.white
    }

    static func keycapSurface(dark: Bool, pressed: Bool) -> Color {
        if pressed {
            return accentBlue(dark: dark).opacity(dark ? 0.24 : 0.14)
        }
        return dark
            ? Color(red: 0.125, green: 0.141, blue: 0.180) // #20242E
            : Color(red: 0.945, green: 0.953, blue: 0.969)
    }

    static func hairline(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
    }

    static func topCatchLight(dark: Bool) -> LinearGradient {
        LinearGradient(
            colors: dark
                ? [Color.white.opacity(0.26), Color.white.opacity(0.05), Color.clear]
                : [Color.white.opacity(0.92), Color.white.opacity(0.35), Color.black.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct OnboardingPressButtonStyle: ButtonStyle {
    var scaleDown: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scaleDown : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - Onboarding Audio & Haptics

@MainActor
private final class OnboardingAudioFeedback {
    static let shared = OnboardingAudioFeedback()

    private var activeSounds: [ObjectIdentifier: NSSound] = [:]

    private init() {}

    func playOptionSelect(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Tink.aiff", volume: 0.09, holdDuration: 0.25)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playStepCheck(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Pop.aiff", volume: 0.16, holdDuration: 0.42)
        }
        performHaptic(.generic, enabled: hapticsEnabled)
    }

    func playSkip(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Tink.aiff", volume: 0.06, holdDuration: 0.20)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playFinale(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Glass.aiff", volume: 0.22, holdDuration: 0.75)
        }
        if hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func playSound(path: String, volume: Float, holdDuration: TimeInterval) {
        guard FileManager.default.fileExists(atPath: path),
              let sound = NSSound(contentsOfFile: path, byReference: true)
        else { return }
        sound.volume = volume
        let key = ObjectIdentifier(sound)
        activeSounds[key] = sound
        sound.play()
        let life = max(holdDuration, sound.duration + 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + life) { [weak self] in
            self?.activeSounds.removeValue(forKey: key)
        }
    }
}

// MARK: - Cursor Finale Ripple Overlay

@MainActor
public final class OnboardingFinaleRippleController {
    private static var activePanel: NSPanel?

    public static func playAtCursor(accent: Color = .accentColor) {
        activePanel?.orderOut(nil)
        activePanel = nil

        let size: CGFloat = 260
        let mouseLoc = NSEvent.mouseLocation
        let center: CGPoint = {
            if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouseLoc) }) {
                return mouseLoc
            }
            if let main = NSScreen.main {
                return CGPoint(x: main.frame.midX, y: main.frame.midY)
            }
            return mouseLoc
        }()

        let frame = CGRect(
            x: center.x - size / 2,
            y: center.y - size / 2,
            width: size,
            height: size
        )

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(
            rootView: OnboardingCursorRippleView(startDate: Date(), accent: accent)
                .frame(width: size, height: size)
        )

        activePanel = panel
        panel.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak panel] in
            panel?.orderOut(nil)
            if activePanel === panel {
                activePanel = nil
            }
        }
    }
}

private struct OnboardingCursorRippleView: View {
    let startDate: Date
    let accent: Color
    private let duration: TimeInterval = 0.72

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                let elapsed = max(0, context.date.timeIntervalSince(startDate))
                let t = min(1.0, elapsed / duration)
                guard t < 1.0 else { return }

                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let easeOut = 1.0 - pow(1.0 - t, 3.0)
                let secondaryT = max(0.0, min(1.0, (t - 0.12) / 0.88))
                let easeSecondary = 1.0 - pow(1.0 - secondaryT, 2.6)

                if t < 0.45 {
                    let coreFade = sin((t / 0.45) * .pi)
                    let coreR = 14 + easeOut * 16
                    let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
                    ctx.fill(
                        Circle().path(in: coreRect),
                        with: .color(Color.white.opacity(0.28 * coreFade))
                    )
                }

                let r1 = 10.0 + easeOut * 92.0
                let rect1 = CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2)
                let alpha1 = (1.0 - t) * 0.88
                ctx.stroke(
                    Circle().path(in: rect1),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.cyan.opacity(alpha1),
                            accent.opacity(alpha1),
                            Color.blue.opacity(alpha1 * 0.85)
                        ]),
                        startPoint: CGPoint(x: rect1.minX, y: rect1.minY),
                        endPoint: CGPoint(x: rect1.maxX, y: rect1.maxY)
                    ),
                    lineWidth: max(1.0, 3.6 * (1.0 - t * 0.7))
                )

                if secondaryT > 0 {
                    let r2 = 8.0 + easeSecondary * 60.0
                    let rect2 = CGRect(x: center.x - r2, y: center.y - r2, width: r2 * 2, height: r2 * 2)
                    let alpha2 = (1.0 - secondaryT) * 0.55
                    ctx.stroke(
                        Circle().path(in: rect2),
                        with: .color(Color.white.opacity(alpha2)),
                        lineWidth: max(0.8, 2.0 * (1.0 - secondaryT * 0.6))
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Live Keycap & Mouse Button Resonance

@MainActor
private final class LiveInputResonanceMonitor: ObservableObject {
    @Published var optionPressed: Bool = false
    @Published var tabPressed: Bool = false
    @Published var spacePressed: Bool = false
    @Published var middleMousePressed: Bool = false
    @Published var rightMousePressed: Bool = false

    private var localMonitor: Any?
    private var globalMonitor: Any?

    func start() {
        stop()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp, .otherMouseDown, .otherMouseUp, .rightMouseDown, .rightMouseUp]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.process(event)
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in
                self?.process(event)
            }
        }
    }

    func stop() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    private func process(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let hasOpt = event.modifierFlags.contains(.option)
            if optionPressed != hasOpt {
                optionPressed = hasOpt
            }
        case .keyDown:
            if event.keyCode == 48 { tabPressed = true }
            if event.keyCode == 49 { spacePressed = true }
        case .keyUp:
            if event.keyCode == 48 { tabPressed = false }
            if event.keyCode == 49 { spacePressed = false }
        case .otherMouseDown:
            if event.buttonNumber == 2 { middleMousePressed = true }
        case .otherMouseUp:
            if event.buttonNumber == 2 { middleMousePressed = false }
        case .rightMouseDown:
            rightMousePressed = true
        case .rightMouseUp:
            rightMousePressed = false
        default:
            break
        }
    }
}

// MARK: - Flow Enums & Baselines

private enum OnboardingStep: Int, CaseIterable {
    case start = 0
    case ringPractice = 1
    case cursorIslandPractice = 2
    case edgeIslandTour = 3
    case dragSplitPractice = 4
    case finale = 5

    var presentationMode: OnboardingWindowPresentationMode {
        switch self {
        case .start: return .centeredStartCard
        case .finale: return .centeredFinaleCard
        case .ringPractice, .cursorIslandPractice, .edgeIslandTour, .dragSplitPractice:
            return .floatingCoachCapsule
        }
    }

    var coachIndex: Int {
        switch self {
        case .ringPractice: return 1
        case .cursorIslandPractice: return 2
        case .edgeIslandTour: return 3
        case .dragSplitPractice: return 4
        default: return 0
        }
    }
}

private enum OnboardingDevicePreset: String, CaseIterable {
    case trackpad
    case mouse
}

// MARK: - Progressive Typeless-Style Onboarding View

public struct OnboardingPermissionView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: StageCoordinator

    public var onPresentationModeChange: (OnboardingWindowPresentationMode) -> Void
    public var onOpenSettings: () -> Void
    public var onDismiss: () -> Void

    @StateObject private var inputMonitor = LiveInputResonanceMonitor()

    @State private var currentStep: OnboardingStep = .start
    @State private var stepBlur: CGFloat = 0
    @State private var navForward: Bool = true
    @State private var stepEnteredAt: Date = Date()
    @State private var secondsInStep: Int = 0

    @State private var permissionUnlocked: Bool = false
    @State private var selectedDevice: OnboardingDevicePreset = .trackpad
    @State private var launchAtLoginEnabled: Bool = false

    // Seed summary captured once at onboarding open
    @State private var seededSummary: (islandCount: Int, ringCount: Int, didSeedIsland: Bool, didSeedRing: Bool) = (0, 0, false, false)

    // Baseline telemetry snapshots
    @State private var baseAppRingSummon: Int = 0
    @State private var baseAppRingSwitch: Int = 0
    @State private var baseSplitRingSummon: Int = 0
    @State private var baseSplitRingComplete: Int = 0
    @State private var baseCursorIslandSummon: Int = 0
    @State private var baseCursorIslandHover: Int = 0
    @State private var baseEdgeDragSnap: Int = 0
    @State private var baseSlotFill: Int = 0
    @State private var baseTopBarSeen: Int = 0

    // Sub-check completion states
    @State private var doneAppRingSwitch: Bool = false
    @State private var doneSplitRingSnap: Bool = false
    @State private var summonedAppRingHint: Bool = false
    @State private var summonedSplitRingHint: Bool = false
    @State private var doneCursorIslandWake: Bool = false
    @State private var triggeredCursorDemoInStep: Bool = false
    @State private var doneDragEdgeSnap: Bool = false
    @State private var doneSlotFill: Bool = false
    @State private var bonusTopBarTriggered: Bool = false

    // Completion wave pulse, finale celebration & advance/demo guards
    @State private var isViewAlive: Bool = false
    @State private var stepCompletionWave: Bool = false
    @State private var finaleAppeared: Bool = false
    @State private var finaleHaloExpanded: Bool = false
    @State private var pendingAdvanceWork: DispatchWorkItem? = nil
    @State private var scheduledDemoWork: DispatchWorkItem? = nil
    @State private var ringSummonFallbackWork: DispatchWorkItem? = nil
    @State private var splitSummonFallbackWork: DispatchWorkItem? = nil

    public init(
        coordinator: StageCoordinator,
        onPresentationModeChange: @escaping (OnboardingWindowPresentationMode) -> Void = { _ in },
        onOpenSettings: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onPresentationModeChange = onPresentationModeChange
        self.onOpenSettings = onOpenSettings
        self.onDismiss = onDismiss
    }

    private var isDark: Bool {
        switch coordinator.settings.appearanceMode {
        case .dark: return true
        case .light: return false
        case .system: return colorScheme == .dark
        }
    }

    private var accentBlue: Color { OnboardingCraftTokens.accentBlue(dark: isDark) }
    private var successGreen: Color { OnboardingCraftTokens.successGreen(dark: isDark) }
    private var soundEnabled: Bool { coordinator.settings.cursorIslandSoundEffects }
    private var hapticsEnabled: Bool { coordinator.settings.radialHapticsEnabled }

    public var body: some View {
        let mode = currentStep.presentationMode
        let targetSize = mode.preferredSize
        let cornerRadius: CGFloat = (mode == .floatingCoachCapsule) ? 24 : 22

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(OnboardingCraftTokens.shellSurface(dark: isDark).opacity(isDark ? 0.84 : 0.72))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(OnboardingCraftTokens.topCatchLight(dark: isDark), lineWidth: 1.0)
                )

            if stepCompletionWave {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(successGreen.opacity(0.75), lineWidth: 2.2)
                    .transition(.opacity)
            }

            ZStack {
                switch currentStep {
                case .start:
                    startCardView
                case .ringPractice:
                    coachContainer(
                        stepTitle: L10n.t("呼出快捷圆环，实战切窗与分屏", "Summon Loop Ring to Switch & Tile"),
                        stageKind: .ring,
                        rightColumn: { ringPracticeColumn }
                    )
                case .cursorIslandPractice:
                    coachContainer(
                        stepTitle: L10n.t("把 Dock 原地召唤到指针旁", "Summon Cursor Island at Pointer"),
                        stageKind: .cursorIsland,
                        rightColumn: { cursorIslandPracticeColumn }
                    )
                case .edgeIslandTour:
                    coachContainer(
                        stepTitle: L10n.t("认识边缘常驻全彩灵动岛", "Meet Your Full-Color Edge Island"),
                        stageKind: .edgeIsland,
                        rightColumn: { edgeIslandTourColumn }
                    )
                case .dragSplitPractice:
                    coachContainer(
                        stepTitle: L10n.t("拖窗贴边分屏，并点选补位卡槽", "Snap a Window & Fill Open Slot"),
                        stageKind: .dragAndTopBar,
                        rightColumn: { dragSplitPracticeColumn }
                    )
                case .finale:
                    finaleCardView
                }
            }
            .id(currentStep)
            .blur(radius: stepBlur)
            .transition(
                .asymmetric(
                    insertion: .move(edge: navForward ? .trailing : .leading)
                        .combined(with: .scale(scale: 0.96))
                        .combined(with: .opacity),
                    removal: .scale(scale: 0.96).combined(with: .opacity)
                )
            )
        }
        .frame(width: targetSize.width, height: targetSize.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84), value: currentStep)
        .preferredColorScheme(isDark ? .dark : .light)
        .onAppear {
            isViewAlive = true
            permissionUnlocked = coordinator.isAccessibilityTrusted
            selectedDevice = (coordinator.settings.inputControlMode == .mouse || coordinator.settings.radialTrigger == .middleClickDrag)
                ? .mouse
                : .trackpad
            launchAtLoginEnabled = coordinator.settings.launchAtLogin
            seededSummary = coordinator.bootstrapOnboardingAppsIfNeeded()
            captureBaselines()
            inputMonitor.start()
            onPresentationModeChange(currentStep.presentationMode)
        }
        .onDisappear {
            isViewAlive = false
            cancelAllScheduledOnboardingTasks()
            inputMonitor.stop()
            coordinator.stopAllOnboardingShowcases()
        }
        .task(id: currentStep) {
            stepEnteredAt = Date()
            secondsInStep = 0

            // Poll permission on .start and tick step dwell clock every 500ms
            while !Task.isCancelled {
                if currentStep == .start && !permissionUnlocked && AXWindowController.isAccessibilityTrusted(promptIfNeeded: false) {
                    handlePermissionGranted()
                }
                secondsInStep = Int(Date().timeIntervalSince(stepEnteredAt))
                try? await Task.sleep(for: .milliseconds(550))
            }
        }
        .onChange(of: coordinator.isAccessibilityTrusted) { _, trusted in
            if trusted && !permissionUnlocked {
                handlePermissionGranted()
            }
        }
        .onChange(of: coordinator.onboardingAppRingSwitchCount) { _, newVal in
            guard currentStep == .ringPractice, !doneAppRingSwitch, newVal > baseAppRingSwitch else { return }
            ringSummonFallbackWork?.cancel()
            ringSummonFallbackWork = nil
            summonedAppRingHint = false
            markCheck { doneAppRingSwitch = true }
            checkRingPracticeComplete()
        }
        .onChange(of: coordinator.onboardingAppRingSummonCount) { _, newVal in
            guard currentStep == .ringPractice, !doneAppRingSwitch, newVal > baseAppRingSummon else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                summonedAppRingHint = true
            }
            ringSummonFallbackWork?.cancel()
            let fallback = DispatchWorkItem {
                guard isViewAlive, currentStep == .ringPractice, !doneAppRingSwitch else { return }
                summonedAppRingHint = false
                markCheck { doneAppRingSwitch = true }
                checkRingPracticeComplete()
            }
            ringSummonFallbackWork = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8, execute: fallback)
        }
        .onChange(of: coordinator.onboardingSplitRingCompleteCount) { _, newVal in
            guard currentStep == .ringPractice, !doneSplitRingSnap, newVal > baseSplitRingComplete else { return }
            splitSummonFallbackWork?.cancel()
            splitSummonFallbackWork = nil
            summonedSplitRingHint = false
            markCheck { doneSplitRingSnap = true }
            checkRingPracticeComplete()
        }
        .onChange(of: coordinator.onboardingSplitRingSummonCount) { _, newVal in
            if currentStep == .ringPractice && !doneSplitRingSnap && newVal > baseSplitRingSummon {
                withAnimation(.easeOut(duration: 0.18)) {
                    summonedSplitRingHint = true
                }
                splitSummonFallbackWork?.cancel()
                let fallback = DispatchWorkItem {
                    guard isViewAlive, currentStep == .ringPractice, !doneSplitRingSnap else { return }
                    summonedSplitRingHint = false
                    markCheck { doneSplitRingSnap = true }
                    checkRingPracticeComplete()
                }
                splitSummonFallbackWork = fallback
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: fallback)
            }
        }
        .onChange(of: coordinator.onboardingCursorIslandHoverCount) { _, newVal in
            guard currentStep == .cursorIslandPractice,
                  !doneCursorIslandWake,
                  coordinator.onboardingCursorIslandSummonCount > baseCursorIslandSummon,
                  newVal > baseCursorIslandHover
            else { return }
            markCheck { doneCursorIslandWake = true }
            let finishDelay: TimeInterval = (triggeredCursorDemoInStep || coordinator.onboardingCursorIslandShowcaseActive) ? 4.8 : 0.75
            scheduleAutoAdvance(delay: finishDelay, from: .cursorIslandPractice)
        }
        .onChange(of: coordinator.onboardingCursorIslandSummonCount) { _, newVal in
            guard currentStep == .cursorIslandPractice, newVal > baseCursorIslandSummon else { return }
            if !triggeredCursorDemoInStep {
                triggeredCursorDemoInStep = true
                coordinator.previewCursorIslandDemoForOnboarding(duration: 4.9)
            }
            if !doneCursorIslandWake && coordinator.onboardingCursorIslandHoverCount > baseCursorIslandHover {
                markCheck { doneCursorIslandWake = true }
                scheduleAutoAdvance(delay: 4.8, from: .cursorIslandPractice)
            }
        }
        .onChange(of: coordinator.onboardingEdgeDragSnapCount) { _, newVal in
            guard currentStep == .dragSplitPractice, !doneDragEdgeSnap, newVal > baseEdgeDragSnap else { return }
            markCheck { doneDragEdgeSnap = true }
            checkDragSplitPracticeComplete()
        }
        .onChange(of: coordinator.onboardingSlotFillCount) { _, newVal in
            guard currentStep == .dragSplitPractice, !doneSlotFill, newVal > baseSlotFill else { return }
            markCheck { doneDragEdgeSnap = true; doneSlotFill = true }
            checkDragSplitPracticeComplete()
        }
        .onChange(of: coordinator.onboardingTopBarSeenCount) { _, newVal in
            guard currentStep == .dragSplitPractice, !bonusTopBarTriggered, newVal > baseTopBarSeen else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                bonusTopBarTriggered = true
            }
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }
    }

    // MARK: - Step 1: Compact Centered Start Card

    private var startCardView: some View {
        let seededText: String = {
            if seededSummary.didSeedIsland || seededSummary.didSeedRing {
                return L10n.t(
                    "已从系统 Dock 同步 \(seededSummary.islandCount) 个应用，并按真实使用频次配好 \(seededSummary.ringCount) 个高频圆环扇区。",
                    "Synced \(seededSummary.islandCount) apps from your Dock and preloaded your top \(seededSummary.ringCount) most-used apps into the Ring."
                )
            }
            return L10n.t(
                "已保留你自定义的 \(seededSummary.islandCount) 个双岛与 \(seededSummary.ringCount) 个圆环应用，随时可在桌面直接演练。",
                "Keeping your \(seededSummary.islandCount) Island apps and \(seededSummary.ringCount) Ring favorites ready for live practice."
            )
        }()

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                OnboardingAppLogoView()
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("在光标处，掌控每一个窗口", "Every Window, Right at Your Cursor"))
                        .font(.system(size: 20, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)
                    Text(L10n.t("45 秒真实桌面实战，用一次就记住", "45-second hands-on walkthrough on your live desktop"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    finishOnboardingAndClose(openSettingsAfter: false)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(OnboardingPressButtonStyle())
                .help(L10n.t("跳过引导直接开始使用", "Skip walkthrough"))
            }

            // Live Dock & Frequency Seed Notice
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentBlue)
                Text(seededText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accentBlue.opacity(isDark ? 0.11 : 0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            // 1. Accessibility Permission Row
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((permissionUnlocked ? successGreen : accentBlue).opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: permissionUnlocked ? "checkmark.shield.fill" : "hand.raised.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(permissionUnlocked ? successGreen : accentBlue)
                        .contentTransition(.symbolEffect(.replace))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("辅助功能权限", "Accessibility Permission"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(
                        permissionUnlocked
                            ? L10n.t("已授权，全局热键与无按键分屏已就绪", "Enabled — hotkeys and window snapping are active")
                            : L10n.t("仅用于本机读取和排布窗口尺寸，零网络采集", "Local only — needed to move and tile your windows")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if permissionUnlocked {
                    Label(L10n.t("已就绪", "Ready"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(successGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(successGreen.opacity(0.13), in: Capsule())
                } else {
                    Button {
                        coordinator.requestAccessibilityPermission()
                    } label: {
                        Text(L10n.t("前往开启", "Enable Now"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(accentBlue, in: Capsule())
                    }
                    .buttonStyle(OnboardingPressButtonStyle())
                }
            }
            .padding(12)
            .background(OnboardingCraftTokens.cardSurface(dark: isDark), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(OnboardingCraftTokens.hairline(dark: isDark), lineWidth: 0.8)
            )

            // 2. Primary Device Selector
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("选择主力操控方式（决定后续上手提示）", "Choose Your Primary Input"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    deviceChoiceCard(
                        preset: .trackpad,
                        icon: "laptopcomputer",
                        title: L10n.t("触控板 + 键盘", "Trackpad + Keys"),
                        detail: L10n.t("长按左 ⌥ 呼圆环 / ⌥ Space 光标岛", "Hold ⌥ Ring / ⌥ Space Cursor Island")
                    )
                    deviceChoiceCard(
                        preset: .mouse,
                        icon: "computermouse.fill",
                        title: L10n.t("鼠标为主", "Mouse Focused"),
                        detail: L10n.t("长按中键呼圆环 / 轻点右键切招", "Hold Middle Ring / Tap Right Action")
                    )
                }
            }

            Spacer(minLength: 0)

            HStack {
                Button {
                    finishOnboardingAndClose(openSettingsAfter: false)
                } label: {
                    Text(L10n.t("跳过引导", "Skip"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
                .buttonStyle(OnboardingPressButtonStyle())

                Spacer()

                Button {
                    applyDevicePreset(selectedDevice)
                    advanceStep(fromAffirmedPractice: true)
                } label: {
                    HStack(spacing: 6) {
                        Text(L10n.t("开始真机上手", "Start Live Practice"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(accentBlue, in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    private func deviceChoiceCard(
        preset: OnboardingDevicePreset,
        icon: String,
        title: String,
        detail: String
    ) -> some View {
        let isSelected = (selectedDevice == preset)
        return Button {
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                selectedDevice = preset
                applyDevicePreset(preset)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isSelected ? accentBlue : .secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                isSelected ? accentBlue.opacity(isDark ? 0.14 : 0.08) : OnboardingCraftTokens.cardSurface(dark: isDark),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentBlue : OnboardingCraftTokens.hairline(dark: isDark),
                        lineWidth: isSelected ? 1.5 : 0.8
                    )
            )
        }
        .buttonStyle(OnboardingPressButtonStyle())
    }

    // MARK: - Floating Coach Capsule Frame (Steps 2–5)

    private func coachContainer<RightContent: View>(
        stepTitle: String,
        stageKind: OnboardingMicroStageKind,
        @ViewBuilder rightColumn: () -> RightContent
    ) -> some View {
        HStack(spacing: 14) {
            // Left: Recessed Micro-Stage Canvas
            OnboardingMicroStageView(
                kind: stageKind,
                device: selectedDevice,
                isDark: isDark,
                accentBlue: accentBlue,
                successGreen: successGreen,
                reduceMotion: reduceMotion
            )
            .frame(width: 176, height: 132)
            .background(
                OnboardingCraftTokens.recessedStage(dark: isDark),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(OnboardingCraftTokens.hairline(dark: isDark), lineWidth: 0.8)
            )

            // Right: Live Practice Instructions, Keycaps, & Controls
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(String(format: "%02d / 04", currentStep.coachIndex))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accentBlue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(accentBlue.opacity(0.13), in: Capsule())

                    Text(stepTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    // Progress dots
                    HStack(spacing: 4) {
                        ForEach(1...4, id: \.self) { idx in
                            Capsule()
                                .fill(idx <= currentStep.coachIndex ? accentBlue : Color.primary.opacity(0.15))
                                .frame(width: idx == currentStep.coachIndex ? 14 : 5, height: 4)
                                .animation(.spring(response: 0.3, dampingFraction: 0.78), value: currentStep)
                        }
                    }

                    Button {
                        advanceStep(fromAffirmedPractice: false)
                    } label: {
                        Text(L10n.t("跳过", "Skip"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(OnboardingPressButtonStyle())
                }

                rightColumn()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - Step 2: Loop Ring Live Practice

    private var ringPracticeColumn: some View {
        let s = coordinator.settings
        let primaryKeyLabel: String = {
            if selectedDevice == .mouse {
                return s.radialTrigger == .middleClickDrag ? L10n.t("长按鼠标中键", "Hold Middle") : shortMouseTriggerName(s)
            }
            switch s.radialKeyboardMode {
            case .modifierHold: return L10n.t("长按 \(shortModifierName(s.radialModifierKey))", "Hold \(shortModifierName(s.radialModifierKey))")
            case .keyCombo: return s.radialKeyboardShortcut.displayString
            case .disabled: return L10n.t("长按左 ⌥", "Hold ⌥")
            }
        }()
        let splitKeyLabel: String = {
            if selectedDevice == .mouse {
                return s.mouseChordAction == .splitRing
                    ? L10n.t("Tab / 轻点右键", "Tab / Tap Right")
                    : L10n.t("按 Tab 切分屏", "Press Tab")
            }
            return L10n.t("Tab / 轻点触控板", "Tab / Tap")
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                liveKeycapBadge(
                    label: primaryKeyLabel,
                    isPressed: selectedDevice == .mouse ? inputMonitor.middleMousePressed : inputMonitor.optionPressed
                )
                Text("+")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                liveKeycapBadge(
                    label: splitKeyLabel,
                    isPressed: selectedDevice == .mouse
                        ? (s.mouseChordAction == .splitRing ? (inputMonitor.rightMousePressed || inputMonitor.tabPressed) : inputMonitor.tabPressed)
                        : inputMonitor.tabPressed
                )
                Spacer(minLength: 0)
                if secondsInStep >= 8 && !(doneAppRingSwitch && doneSplitRingSnap) {
                    rescueDeviceSwitchChip
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                practiceCheckRow(
                    index: "1",
                    text: summonedAppRingHint && !doneAppRingSwitch
                        ? L10n.t("已打开圆环！指向任意应用松手即切换（可双指滑缩放）", "Ring open! Point to any app and release (scroll to resize)")
                        : L10n.t("呼出圆环并指向松手，切换一个真实高频应用", "Summon the ring and release on a frequent app"),
                    completed: doneAppRingSwitch
                )
                practiceCheckRow(
                    index: "2",
                    text: summonedSplitRingHint && !doneSplitRingSnap
                        ? L10n.t("已进入分屏环！滑选左/右/四角松手即可分屏", "Split Ring open! Point left, right or corner and release")
                        : L10n.t("圆环内切入分屏环，把当前真实窗口分屏一次（滚轮可 45%~100% 缩放）", "Enter Split Ring to tile your active window (scroll 45%–100% to resize)"),
                    completed: doneSplitRingSnap
                )
            }
        }
    }

    // MARK: - Step 3: Cursor Island Live Practice

    private var cursorIslandPracticeColumn: some View {
        let s = coordinator.settings
        let primaryLabel: String = {
            if selectedDevice == .mouse && s.mouseChordAction == .cursorIsland {
                return L10n.t("长按中键 + 点右键", "Hold Mid + Tap Right")
            }
            return s.effectiveCursorIslandShortcut?.displayString ?? "⌥ Space"
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if selectedDevice == .mouse && s.mouseChordAction == .cursorIsland {
                    liveKeycapBadge(label: L10n.t("中键", "Mid"), isPressed: inputMonitor.middleMousePressed)
                    Text("+").font(.system(size: 11)).foregroundStyle(.secondary)
                    liveKeycapBadge(label: L10n.t("轻点右键", "Right"), isPressed: inputMonitor.rightMousePressed)
                } else {
                    liveKeycapBadge(label: "⌥", isPressed: inputMonitor.optionPressed)
                    Text("+").font(.system(size: 11)).foregroundStyle(.secondary)
                    liveKeycapBadge(label: "Space", isPressed: inputMonitor.spacePressed)
                    if !(primaryLabel.contains("⌥") && primaryLabel.contains("Space")) {
                        liveKeycapBadge(label: primaryLabel, isPressed: false)
                    }
                }
                Spacer(minLength: 0)
                if secondsInStep >= 8 && !doneCursorIslandWake {
                    rescueDeviceSwitchChip
                }
            }

            practiceCheckRow(
                index: "1",
                text: (triggeredCursorDemoInStep && !doneCursorIslandWake)
                    ? L10n.t("光标岛已弹出！请划过下排暗影图标并看桌面拖拽/Q退实机演示", "Cursor Island open! Hover dormant icons & watch live Drag/Q demo")
                    : L10n.t("原地召唤双行光标岛，鼠标滑过下排暗影图标唤醒全彩", "Summon Cursor Island & hover dormant icons to light up full color"),
                completed: doneCursorIslandWake
            )

            HStack(spacing: 6) {
                Text(L10n.t("小技巧：滑选时按 Q 瞬退应用；设置可切换双行 / 单行。", "Tip: Press Q on live icons to quit; toggle 2-Row/1-Row in Settings."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    triggeredCursorDemoInStep = true
                    coordinator.previewCursorIslandDemoForOnboarding(duration: 4.9)
                } label: {
                    let running = coordinator.onboardingCursorIslandShowcaseActive
                    Label(
                        running ? L10n.t("正在实机演示...", "Demo Running...") : L10n.t("演示拖拽与 Q 退", "Demo Drag & Q"),
                        systemImage: running ? "dot.radiowaves.left.and.right" : "sparkles"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(accentBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(accentBlue.opacity(running ? 0.18 : 0.11), in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())

                if doneCursorIslandWake {
                    Button {
                        advanceStep(fromAffirmedPractice: true)
                    } label: {
                        Text(L10n.t("下一步", "Next"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(accentBlue, in: Capsule())
                    }
                    .buttonStyle(OnboardingPressButtonStyle())
                }
            }
        }
        .onDisappear {
            coordinator.stopCursorIslandOnboardingShowcase()
        }
    }

    // MARK: - Step 4: Edge Dynamic Island Live Desktop Showcase

    private var edgeIslandTourColumn: some View {
        let isRadialOnly = (coordinator.settings.dockShape == .radialOnly)
        let showcaseRunning = coordinator.onboardingEdgeIslandHighlightActive

        return VStack(alignment: .leading, spacing: 7) {
            Text(
                isRadialOnly
                    ? L10n.t("当前处于「仅光标岛」极简模式，边缘岛暂未开启。点击下方可一键启用并在桌面顶边实机演示效果。", "Edge Island is currently off in Cursor-Only mode. Click below to enable and see it expand live on your desktop.")
                    : L10n.t("看屏幕边缘：完整原生全彩灵动岛已实机展开并演示拖出分屏。平时它收成细胶囊并留未读红点，移入即可展开。", "Look at your screen edge: your full-color Edge Island just expanded live to demo drag-to-split. At rest it stays slim with unread badges.")
            )
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(3)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    if isRadialOnly {
                        coordinator.setDockShape(.dynamicIsland)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            coordinator.pulseEdgeIslandForOnboarding()
                        }
                    } else {
                        coordinator.pulseEdgeIslandForOnboarding()
                    }
                } label: {
                    Label(
                        isRadialOnly
                            ? L10n.t("启用并实机演示边缘岛", "Enable & Demo Edge Island")
                            : (showcaseRunning ? L10n.t("正在桌面实机演示...", "Live Demo Running...") : L10n.t("再看一遍实机演示", "Replay Live Demo")),
                        systemImage: showcaseRunning ? "dot.radiowaves.left.and.right" : "sparkles"
                    )
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accentBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(accentBlue.opacity(showcaseRunning ? 0.17 : 0.11), in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())

                Spacer()

                Button {
                    advanceStep(fromAffirmedPractice: true)
                } label: {
                    HStack(spacing: 5) {
                        Text(L10n.t("了解了，下一步", "Got It, Next"))
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(accentBlue, in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())
            }
        }
        .onAppear {
            guard coordinator.settings.dockShape == .dynamicIsland else { return }
            scheduleStepDemo(delay: 0.16) {
                guard currentStep == .edgeIslandTour else { return }
                coordinator.pulseEdgeIslandForOnboarding()
            }
        }
        .onDisappear {
            scheduledDemoWork?.cancel()
            scheduledDemoWork = nil
            coordinator.stopEdgeIslandOnboardingShowcase()
        }
    }

    // MARK: - Step 5: Real Drag Snap + Open-Slot Fill + Live Top Snap Bar Showcase

    private var dragSplitPracticeColumn: some View {
        let topBarRunning = coordinator.onboardingTopBarShowcaseActive

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4.5) {
                practiceCheckRow(
                    index: "1",
                    text: L10n.t("拖动任意真实窗口靠左 / 右边缘松手，体验无按键二分屏", "Drag any live window to the left or right edge and release"),
                    completed: doneDragEdgeSnap
                )
                practiceCheckRow(
                    index: "2",
                    text: L10n.t("点击对侧弹出的补位条应用，完成双窗补位", "Pick an app from Snap Assist to fill the open side"),
                    completed: doneSlotFill
                )
            }

            HStack(spacing: 6) {
                Image(systemName: bonusTopBarTriggered ? "checkmark.circle.fill" : "arrow.up.to.line")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(bonusTopBarTriggered ? successGreen : accentBlue)
                Text(L10n.t("顶进菜单栏出 5 卡顶栏与 100% 全屏（双击标题栏还原）", "Menu bar hosts Top Snap Bar & Full Screen (double-click exits)"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    coordinator.previewTopSnapBarForOnboarding()
                } label: {
                    Label(
                        topBarRunning ? L10n.t("顶栏演示中...", "Showing Bar...") : L10n.t("演示顶栏", "Demo Top Bar"),
                        systemImage: topBarRunning ? "dot.radiowaves.left.and.right" : "menubar.dock.rectangle"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(accentBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(accentBlue.opacity(topBarRunning ? 0.18 : 0.11), in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())

                Button {
                    coordinator.stopTopSnapBarOnboardingShowcase()
                    OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.open(home, configuration: cfg, completionHandler: nil)
                } label: {
                    Text(L10n.t("开个访达", "Open Finder"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())
            }
        }
        .onAppear {
            scheduleStepDemo(delay: 0.24) {
                guard currentStep == .dragSplitPractice, !doneDragEdgeSnap else { return }
                coordinator.previewTopSnapBarForOnboarding(duration: 4.8)
            }
        }
        .onDisappear {
            scheduledDemoWork?.cancel()
            scheduledDemoWork = nil
            coordinator.stopTopSnapBarOnboardingShowcase()
        }
    }

    // MARK: - Finale Card

    private var finaleCardView: some View {
        let pills: [(icon: String, label: String, active: Bool)] = [
            ("circle.hexagongrid.fill", L10n.t("快捷圆环", "Loop Ring"), doneAppRingSwitch || doneSplitRingSnap),
            ("capsule.fill", L10n.t("光标岛", "Cursor Island"), doneCursorIslandWake),
            ("dock.rectangle", L10n.t("边缘灵动岛", "Edge Island"), true),
            ("rectangle.split.2x1.fill", L10n.t("拖拽与补位", "Snap & Fill"), doneDragEdgeSnap || doneSlotFill)
        ]

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(successGreen.opacity(finaleHaloExpanded ? 0.0 : 0.55), lineWidth: 2.5)
                        .frame(width: finaleHaloExpanded ? 70 : 44, height: finaleHaloExpanded ? 70 : 44)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.75), value: finaleHaloExpanded)

                    Circle()
                        .fill(successGreen.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(successGreen)
                }
                .scaleEffect(finaleAppeared ? 1.0 : 0.58)
                .animation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.62), value: finaleAppeared)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("上手完成，随时开飞", "All Set and Ready"))
                        .font(.system(size: 19.5, weight: .semibold))
                        .tracking(-0.4)
                    Text(L10n.t("核心招式已就位，你的桌面工作流已装配完毕", "Your workspace is tuned with real Dock & frequency apps"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                ForEach(Array(pills.enumerated()), id: \.offset) { idx, item in
                    unlockedSummaryPill(icon: item.icon, label: item.label, active: item.active)
                        .opacity(finaleAppeared ? 1.0 : 0.0)
                        .offset(y: finaleAppeared ? 0 : 8)
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78).delay(Double(idx) * 0.055),
                            value: finaleAppeared
                        )
                }
            }
            .onAppear {
                finaleAppeared = false
                finaleHaloExpanded = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    finaleAppeared = true
                    finaleHaloExpanded = true
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("开箱已默认帮你：", "Configured out of the box:"))
                    .font(.system(size: 12, weight: .semibold))
                Text(L10n.t("1. 双岛与引导条已直接同步你的系统 Dock 应用，后续可在「设置 > 双岛」自由增删或切回单行 Dock。", "1. Edge Island and Cursor Island mirrored your macOS Dock; customize apps or toggle 2-Row / 1-Row anytime in Settings."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(L10n.t("2. 快捷圆环已按你本机真实使用频次筛选常用软件，也可随时在「设置 > 圆环」手动调整顺序与外观。", "2. Loop Ring ranked your real most-used apps automatically; reorder or restyle them anytime in Settings > Ring."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OnboardingCraftTokens.cardSurface(dark: isDark), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(OnboardingCraftTokens.hairline(dark: isDark), lineWidth: 0.8)
            )

            Toggle(isOn: Binding(
                get: { launchAtLoginEnabled },
                set: { enabled in
                    launchAtLoginEnabled = enabled
                    coordinator.updateSettings { $0.launchAtLogin = enabled }
                }
            )) {
                Text(L10n.t("登录 Mac 时自动启动 iRing", "Launch iRing automatically at login"))
                    .font(.system(size: 12.5, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Spacer(minLength: 0)

            HStack {
                Button {
                    finishOnboardingAndClose(openSettingsAfter: true)
                } label: {
                    Text(L10n.t("打开偏好设置", "Open Settings"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(accentBlue)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(accentBlue.opacity(0.11), in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())

                Spacer()

                Button {
                    finishOnboardingAndClose(openSettingsAfter: false)
                } label: {
                    HStack(spacing: 6) {
                        Text(L10n.t("开始使用 iRing", "Start Using iRing"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(accentBlue, in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }

    // MARK: - Small Reusable Coach Building Blocks

    private func liveKeycapBadge(label: String, isPressed: Bool) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(isPressed ? accentBlue : .primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                OnboardingCraftTokens.keycapSurface(dark: isDark, pressed: isPressed),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isPressed ? accentBlue.opacity(0.85) : OnboardingCraftTokens.hairline(dark: isDark),
                        lineWidth: isPressed ? 1.2 : 0.8
                    )
            )
            .scaleEffect(isPressed ? 0.93 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isPressed)
    }

    private func practiceCheckRow(index: String, text: String, completed: Bool) -> some View {
        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(completed ? successGreen : Color.primary.opacity(0.10))
                    .frame(width: 17, height: 17)
                if completed {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                } else {
                    Text(index)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Text(text)
                .font(.system(size: 12, weight: completed ? .semibold : .medium))
                .foregroundStyle(completed ? successGreen : .primary)
                .lineLimit(1)
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.76), value: completed)
    }

    private var rescueDeviceSwitchChip: some View {
        Button {
            let next: OnboardingDevicePreset = (selectedDevice == .trackpad) ? .mouse : .trackpad
            selectedDevice = next
            applyDevicePreset(next)
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        } label: {
            Text(
                selectedDevice == .trackpad
                    ? L10n.t("在用鼠标？切为鼠标提示", "Using mouse?")
                    : L10n.t("在用触控板？切回键盘", "Using trackpad?")
            )
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(accentBlue)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(accentBlue.opacity(0.10), in: Capsule())
        }
        .buttonStyle(OnboardingPressButtonStyle())
        .transition(.opacity)
    }

    private func unlockedSummaryPill(icon: String, label: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? successGreen : .secondary)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(
            (active ? successGreen : Color.primary).opacity(active ? 0.11 : 0.06),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    // MARK: - Actions & Progression Logic

    private func handlePermissionGranted() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.76)) {
            permissionUnlocked = true
        }
        coordinator.isAccessibilityTrusted = true
        coordinator.onAccessibilityTrustChanged?(true)
        OnboardingAudioFeedback.shared.playStepCheck(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
    }

    private func captureBaselines() {
        baseAppRingSummon = coordinator.onboardingAppRingSummonCount
        baseAppRingSwitch = coordinator.onboardingAppRingSwitchCount
        baseSplitRingSummon = coordinator.onboardingSplitRingSummonCount
        baseSplitRingComplete = coordinator.onboardingSplitRingCompleteCount
        baseCursorIslandSummon = coordinator.onboardingCursorIslandSummonCount
        baseCursorIslandHover = coordinator.onboardingCursorIslandHoverCount
        baseEdgeDragSnap = coordinator.onboardingEdgeDragSnapCount
        baseSlotFill = coordinator.onboardingSlotFillCount
        baseTopBarSeen = coordinator.onboardingTopBarSeenCount
    }

    private func markCheck(_ update: () -> Void) {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.75)) {
            update()
        }
        OnboardingAudioFeedback.shared.playStepCheck(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
    }

    private func checkRingPracticeComplete() {
        guard doneAppRingSwitch && doneSplitRingSnap else { return }
        scheduleAutoAdvance(delay: 0.55, from: .ringPractice)
    }

    private func checkDragSplitPracticeComplete() {
        guard doneDragEdgeSnap && doneSlotFill else { return }
        scheduleAutoAdvance(delay: 0.55, from: .dragSplitPractice)
    }

    private func cancelAllScheduledOnboardingTasks() {
        pendingAdvanceWork?.cancel()
        pendingAdvanceWork = nil
        scheduledDemoWork?.cancel()
        scheduledDemoWork = nil
        ringSummonFallbackWork?.cancel()
        ringSummonFallbackWork = nil
        splitSummonFallbackWork?.cancel()
        splitSummonFallbackWork = nil
    }

    private func scheduleStepDemo(delay: TimeInterval, action: @escaping () -> Void) {
        scheduledDemoWork?.cancel()
        let work = DispatchWorkItem {
            guard isViewAlive else { return }
            action()
        }
        scheduledDemoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleAutoAdvance(delay: TimeInterval, from step: OnboardingStep) {
        pendingAdvanceWork?.cancel()
        let work = DispatchWorkItem {
            guard isViewAlive, currentStep == step else { return }
            advanceStep(fromAffirmedPractice: true)
        }
        pendingAdvanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func advanceStep(fromAffirmedPractice: Bool) {
        cancelAllScheduledOnboardingTasks()
        coordinator.stopAllOnboardingShowcases()
        summonedAppRingHint = false
        summonedSplitRingHint = false
        triggeredCursorDemoInStep = false

        guard let next = OnboardingStep(rawValue: currentStep.rawValue + 1) else {
            finishOnboardingAndClose(openSettingsAfter: false)
            return
        }

        if fromAffirmedPractice {
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.16)) {
                    stepCompletionWave = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
                    withAnimation(.easeOut(duration: 0.20)) {
                        stepCompletionWave = false
                    }
                }
            }
        } else {
            OnboardingAudioFeedback.shared.playSkip(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }

        captureBaselines()
        let previousMode = currentStep.presentationMode
        let nextMode = next.presentationMode
        if previousMode != nextMode {
            onPresentationModeChange(nextMode)
        }

        if reduceMotion {
            currentStep = next
        } else {
            withAnimation(.easeOut(duration: 0.11)) {
                stepBlur = 2.0
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                navForward = true
                currentStep = next
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeOut(duration: 0.18)) {
                    stepBlur = 0
                }
            }
        }

        if next == .finale {
            OnboardingAudioFeedback.shared.playFinale(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
            if !reduceMotion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    OnboardingFinaleRippleController.playAtCursor(accent: accentBlue)
                }
            }
        }
    }

    private func finishOnboardingAndClose(openSettingsAfter: Bool) {
        isViewAlive = false
        cancelAllScheduledOnboardingTasks()
        coordinator.stopAllOnboardingShowcases()
        coordinator.updateSettings {
            $0.hasCompletedOnboarding = true
        }
        OnboardingAudioFeedback.shared.playFinale(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        OnboardingFinaleRippleController.playAtCursor(accent: accentBlue)
        onDismiss()
        if openSettingsAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                onOpenSettings()
            }
        }
    }

    private func applyDevicePreset(_ preset: OnboardingDevicePreset) {
        coordinator.updateSettings { s in
            switch preset {
            case .trackpad:
                s.applyInputControlMode(.trackpad)
                s.radialTrigger = .optionRightDrag
                s.splitMouseTrigger = .disabled
                s.radialKeyboardMode = .modifierHold
                s.radialModifierKey = .leftOption
                s.splitKeyboardMode = .disabled
                s.splitRingHotkeyEnabled = false
                s.ringScrollResizeEnabled = true
                s.radialHapticsEnabled = true
                s.mouseChordAction = .cursorIsland
                if s.optionKeyboardRole != .holdAppTabSplit && s.optionKeyboardRole != .holdSplitTabApp {
                    s.applyOptionKeyboardRole(.holdAppTabSplit)
                }
            case .mouse:
                s.applyInputControlMode(.mouse)
                s.radialTrigger = .middleClickDrag
                s.splitMouseTrigger = .disabled
                s.mouseChordAction = .cursorIsland
                s.radialKeyboardMode = .modifierHold
                s.radialModifierKey = .leftOption
                s.splitKeyboardMode = .disabled
                s.splitRingHotkeyEnabled = false
                s.ringScrollResizeEnabled = true
            }
        }
    }

    private func shortModifierName(_ key: RadialModifierKey) -> String {
        switch key {
        case .leftOption: return L10n.t("左 ⌥", "Left ⌥")
        case .leftControl: return L10n.t("左 ⌃", "Left ⌃")
        case .fnKey: return "Fn"
        case .rightOption: return L10n.t("右 ⌥", "Right ⌥")
        case .rightCommand: return L10n.t("右 ⌘", "Right ⌘")
        case .controlOption: return "⌃+⌥"
        }
    }

    private func shortMouseTriggerName(_ settings: StageSettings) -> String {
        switch settings.radialTrigger {
        case .middleClickDrag: return L10n.t("鼠标中键", "Middle Click")
        case .optionMiddleClick: return L10n.t("⌥+中键", "⌥+Middle")
        case .optionRightDrag: return L10n.t("⌥+右键", "⌥+Right")
        case .customMouse: return settings.customMouseTriggerDisplayString
        case .disabled: return L10n.t("未设", "Off")
        }
    }
}

// MARK: - Mini Logo Emblem

private struct OnboardingAppLogoView: View {
    var body: some View {
        let logoImage: NSImage? = {
            if Bundle.main.bundleURL.pathExtension == "app" {
                return NSApp.applicationIconImage
            }
            return nil
        }()

        Group {
            if let logoImage {
                Image(nsImage: logoImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                ZStack {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [.blue, .cyan, .indigo, .blue],
                                center: .center
                            ),
                            lineWidth: 6.5
                        )
                    Circle()
                        .fill(Color.blue.opacity(0.22))
                        .frame(width: 14, height: 14)
                }
                .padding(4)
            }
        }
        .shadow(color: .black.opacity(0.20), radius: 6, y: 2)
    }
}

// MARK: - 120Hz Pure SwiftUI Canvas Micro-Stage Illustrations

private enum OnboardingMicroStageKind {
    case ring
    case cursorIsland
    case edgeIsland
    case dragAndTopBar
}

private struct OnboardingMicroStageView: View {
    let kind: OnboardingMicroStageKind
    let device: OnboardingDevicePreset
    let isDark: Bool
    let accentBlue: Color
    let successGreen: Color
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let cycle = reduceMotion ? 1.4 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.5)
            Canvas { ctx, size in
                switch kind {
                case .ring:
                    drawRingStage(ctx: ctx, size: size, t: cycle)
                case .cursorIsland:
                    drawCursorIslandStage(ctx: ctx, size: size, t: cycle)
                case .edgeIsland:
                    drawEdgeIslandStage(ctx: ctx, size: size, t: cycle)
                case .dragAndTopBar:
                    drawDragAndTopBarStage(ctx: ctx, size: size, t: cycle)
                }
            }
        }
    }

    private func drawRingStage(ctx: GraphicsContext, size: CGSize, t: Double) {
        let center = CGPoint(x: size.width * 0.50, y: size.height * 0.50)
        // Phase 0 (0..1.5s): App switcher ring with highlighted radial wedge
        // Phase 1 (1.5..3.0s): Split ring left-half preview
        // Phase 2 (3.0..4.5s): Continuous 55% -> 92% scroll resize wave
        let phase = Int(t / 1.5) % 3
        let localT = t.truncatingRemainder(dividingBy: 1.5)
        let ringRadius: CGFloat = min(size.width, size.height) * 0.29
        let appear = min(1.0, localT / 0.25)
        let scale = 0.86 + 0.14 * (1.0 - pow(1.0 - appear, 3.0))

        if phase == 1 {
            let desktop = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 20)
            let half = CGRect(x: desktop.minX + 3, y: desktop.minY + 3, width: desktop.width * 0.48, height: desktop.height - 6)
            ctx.fill(RoundedRectangle(cornerRadius: 6).path(in: half), with: .color(accentBlue.opacity(0.22)))
            ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: half), with: .color(accentBlue.opacity(0.85)), lineWidth: 1.2)
        } else if phase == 2 {
            let resizeP = min(1.0, max(0.0, (localT - 0.15) / 1.05))
            let ratio = 0.56 + 0.34 * CGFloat(0.5 - 0.5 * cos(resizeP * .pi))
            let w = (size.width - 24) * ratio
            let h = (size.height - 24) * ratio
            let previewWin = CGRect(x: center.x - w * 0.5, y: center.y - h * 0.5, width: w, height: h)
            ctx.fill(RoundedRectangle(cornerRadius: 7).path(in: previewWin), with: .color(accentBlue.opacity(0.18)))
            ctx.stroke(RoundedRectangle(cornerRadius: 7).path(in: previewWin), with: .color(accentBlue.opacity(0.82)), lineWidth: 1.2)
        }

        // Base ring track
        let ringRect = CGRect(
            x: center.x - ringRadius * scale,
            y: center.y - ringRadius * scale,
            width: ringRadius * 2 * scale,
            height: ringRadius * 2 * scale
        )
        ctx.stroke(
            Circle().path(in: ringRect),
            with: .color((isDark ? Color.white : Color.black).opacity(0.14)),
            lineWidth: 13
        )

        // Sweeping active wedge arc
        let selectedIdx = phase == 1 ? 4 : (phase == 2 ? 2 : 1)
        let selAngle = -Double.pi / 2 + Double(selectedIdx) * (2.0 * .pi / 6.0)
        var wedge = Path()
        wedge.addArc(
            center: center,
            radius: ringRadius * scale,
            startAngle: Angle(radians: selAngle - .pi / 6.0),
            endAngle: Angle(radians: selAngle + .pi / 6.0),
            clockwise: false
        )
        ctx.stroke(wedge, with: .color(accentBlue.opacity(0.45)), style: StrokeStyle(lineWidth: 14, lineCap: .round))

        // 6 sector nodes
        let nodeColors: [Color] = [.blue, .cyan, .indigo, .teal, .mint, accentBlue]
        for i in 0..<6 {
            let angle = -Double.pi / 2 + Double(i) * (2.0 * .pi / 6.0)
            let r = ringRadius * scale
            let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
            let isSel = (i == selectedIdx)
            let dotR: CGFloat = isSel ? 7.4 : 5.0
            let nodeRect = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
            ctx.fill(
                Circle().path(in: nodeRect),
                with: .color(phase == 1 ? (isSel ? accentBlue : Color.gray.opacity(0.45)) : nodeColors[i].opacity(isSel ? 1.0 : 0.72))
            )
            if isSel {
                ctx.stroke(Circle().path(in: nodeRect.insetBy(dx: -2, dy: -2)), with: .color(.white.opacity(0.88)), lineWidth: 1.4)
            }
        }

        // Moving pointer toward selected sector
        let pull = min(1.0, max(0.0, (localT - 0.20) / 0.55))
        let pDist = (ringRadius * 0.78) * CGFloat(pull)
        let pointerPt = CGPoint(x: center.x + CGFloat(cos(selAngle)) * pDist, y: center.y + CGFloat(sin(selAngle)) * pDist)
        drawMiniPointer(ctx: ctx, at: pointerPt)
    }

    private func drawCursorIslandStage(ctx: GraphicsContext, size: CGSize, t: Double) {
        let pW: CGFloat = 136
        let pH: CGFloat = 58
        let popIn = min(1.0, t / 0.30)
        let popScale = 0.88 + 0.12 * (1.0 - pow(1.0 - popIn, 3.0))
        let scaledW = pW * CGFloat(popScale)
        let scaledH = pH * CGFloat(popScale)
        let box = CGRect(x: (size.width - scaledW) * 0.5, y: (size.height - scaledH) * 0.52, width: scaledW, height: scaledH)

        // Pill shell
        let shell = RoundedRectangle(cornerRadius: 15, style: .continuous).path(in: box)
        ctx.fill(shell, with: .color(isDark ? Color.white.opacity(0.08 * popIn) : Color.black.opacity(0.06 * popIn)))
        ctx.stroke(shell, with: .color(isDark ? Color.white.opacity(0.24 * popIn) : Color.black.opacity(0.14 * popIn)), lineWidth: 0.9)

        // Divider
        let divRect = CGRect(x: box.minX + 12, y: box.midY, width: box.width - 24, height: 0.8)
        ctx.fill(Path(divRect), with: .color(Color.gray.opacity(0.32)))

        // Top row: running colorful icons
        let colors: [Color] = [.blue, .green, .orange, .cyan]
        for i in 0..<4 {
            let ix = box.minX + 20 + CGFloat(i) * 26
            let iy = box.minY + 8
            let r = CGRect(x: ix, y: iy, width: 18, height: 18)
            ctx.fill(RoundedRectangle(cornerRadius: 5).path(in: r), with: .color(colors[i].opacity(popIn)))
        }

        // Bottom row: smooth multi-icon dormant-to-vivid hover wave
        let dormantColors: [Color] = [.purple, .pink, .mint, .indigo]
        let sweep = max(0.0, min(1.0, (t - 0.55) / 3.1))
        let ptrX = box.minX + 22 + CGFloat(sweep) * 90
        let ptrY = box.midY + 16
        for i in 0..<4 {
            let ix = box.minX + 28 + CGFloat(i) * 22
            let iy = box.midY + 7
            let centerX = ix + 7.5
            let dist = abs(ptrX - centerX)
            let wake = max(0.0, min(1.0, 1.0 - Double(dist) / 22.0))
            let s = 15.0 + 3.2 * CGFloat(wake)
            let r = CGRect(x: centerX - s * 0.5, y: iy + 7.5 - s * 0.5, width: s, height: s)
            ctx.fill(
                RoundedRectangle(cornerRadius: 4.5).path(in: r),
                with: .color(Color.gray.opacity((isDark ? 0.36 : 0.42) * (1.0 - wake)))
            )
            ctx.fill(
                RoundedRectangle(cornerRadius: 4.5).path(in: r),
                with: .color(dormantColors[i].opacity(wake))
            )
            if wake > 0.25 {
                ctx.stroke(RoundedRectangle(cornerRadius: 4.5).path(in: r.insetBy(dx: -1.4, dy: -1.4)), with: .color(.white.opacity(0.8 * wake)), lineWidth: 1)
            }
        }

        drawMiniPointer(ctx: ctx, at: CGPoint(x: ptrX, y: ptrY))
    }

    private func drawEdgeIslandStage(ctx: GraphicsContext, size: CGSize, t: Double) {
        let frame = CGRect(x: 12, y: 12, width: size.width - 24, height: size.height - 24)
        ctx.stroke(RoundedRectangle(cornerRadius: 10).path(in: frame), with: .color(Color.gray.opacity(0.32)), lineWidth: 1)

        // Expanded Edge Island along top edge with unread badge dot
        let expand = min(1.0, max(0.0, t / 0.55))
        let islandW: CGFloat = 58 + 58 * CGFloat(expand)
        let islandRect = CGRect(x: frame.midX - islandW * 0.5, y: frame.minY + 3, width: islandW, height: 22)
        ctx.fill(Capsule().path(in: islandRect), with: .color(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)))
        ctx.stroke(Capsule().path(in: islandRect), with: .color(accentBlue.opacity(0.45 * expand)), lineWidth: 1.0)

        let dotColors: [Color] = [.blue, .orange, .green, .indigo]
        for i in 0..<4 {
            let ix = islandRect.minX + 12 + CGFloat(i) * (islandW - 34) / 3
            let r = CGRect(x: ix, y: islandRect.minY + 4, width: 13, height: 13)
            ctx.fill(RoundedRectangle(cornerRadius: 3.5).path(in: r), with: .color(dotColors[i]))
            if i == 1 {
                let badge = CGRect(x: r.maxX - 3, y: r.minY - 2, width: 4.5, height: 4.5)
                ctx.fill(Circle().path(in: badge), with: .color(.red))
            }
        }

        // Dragging icon along curved path toward left half preview
        let dragP = max(0.0, min(1.0, (t - 1.0) / 1.8))
        if dragP > 0 {
            let eased = 1.0 - pow(1.0 - dragP, 2.4)
            let preview = CGRect(x: frame.minX + 4, y: frame.minY + 30, width: frame.width * 0.46, height: frame.height - 34)
            ctx.fill(RoundedRectangle(cornerRadius: 6).path(in: preview), with: .color(accentBlue.opacity(0.22 * eased)))
            ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: preview), with: .color(accentBlue.opacity(0.85 * eased)), lineWidth: 1.2)
            let ghostPt = CGPoint(
                x: islandRect.midX - CGFloat(eased) * 44,
                y: islandRect.maxY + CGFloat(eased * eased) * 34
            )
            let ghost = CGRect(x: ghostPt.x - 8, y: ghostPt.y - 8, width: 16, height: 16)
            ctx.fill(RoundedRectangle(cornerRadius: 4).path(in: ghost), with: .color(.blue.opacity(0.92)))
            drawMiniPointer(ctx: ctx, at: ghostPt)
        } else {
            drawMiniPointer(ctx: ctx, at: CGPoint(x: islandRect.midX, y: islandRect.midY + 2))
        }
    }

    private func drawDragAndTopBarStage(ctx: GraphicsContext, size: CGSize, t: Double) {
        let frame = CGRect(x: 12, y: 12, width: size.width - 24, height: size.height - 24)
        ctx.stroke(RoundedRectangle(cornerRadius: 10).path(in: frame), with: .color(Color.gray.opacity(0.30)), lineWidth: 1)

        // Phase 0..2.1s: Drag window to left edge & Snap Assist fills right
        // Phase 2.1..4.5s: Push dragged window upward into menu bar -> 5-card Top Bar slides down -> Full Screen -> double-click titlebar pulse
        if t < 2.1 {
            let p = min(1.0, max(0.0, t / 0.85))
            let leftHalf = CGRect(x: frame.minX + 4, y: frame.minY + 14, width: frame.width * 0.46, height: frame.height - 18)
            ctx.fill(RoundedRectangle(cornerRadius: 6).path(in: leftHalf), with: .color(accentBlue.opacity(0.20 * p)))
            ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: leftHalf), with: .color(accentBlue.opacity(0.82 * p)), lineWidth: 1.2)

            if t >= 0.90 {
                let assist = CGRect(x: frame.midX + 10, y: frame.midY - 8, width: 52, height: 20)
                ctx.fill(Capsule().path(in: assist), with: .color(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.10)))
                let dotR = CGRect(x: assist.minX + 8, y: assist.minY + 4, width: 12, height: 12)
                ctx.fill(RoundedRectangle(cornerRadius: 3).path(in: dotR), with: .color(.green))
                let rightHalf = CGRect(x: frame.midX + 2, y: frame.minY + 14, width: frame.width * 0.46, height: frame.height - 18)
                ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: rightHalf), with: .color(successGreen.opacity(0.75)), lineWidth: 1)
                drawMiniPointer(ctx: ctx, at: CGPoint(x: dotR.midX, y: dotR.midY))
            } else {
                drawMiniPointer(ctx: ctx, at: CGPoint(x: frame.midX - CGFloat(p) * 58, y: frame.midY))
            }
        } else {
            let localT = t - 2.1
            let menuBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 11)
            ctx.fill(Path(menuBar), with: .color(Color.gray.opacity(0.20)))

            let pushP = min(1.0, localT / 0.55)
            let barSlide = min(1.0, max(0.0, (localT - 0.35) / 0.35))
            let barY = frame.minY + 14 - 8 * (1.0 - CGFloat(barSlide))
            let topBar = CGRect(x: frame.midX - 54, y: barY, width: 108, height: 22)

            if barSlide > 0.02 {
                ctx.fill(RoundedRectangle(cornerRadius: 8).path(in: topBar), with: .color(isDark ? Color.white.opacity(0.14 * barSlide) : Color.black.opacity(0.10 * barSlide)))
                ctx.stroke(RoundedRectangle(cornerRadius: 8).path(in: topBar), with: .color(accentBlue.opacity(0.65 * barSlide)), lineWidth: 0.9)

                for i in 0..<5 {
                    let card = CGRect(x: topBar.minX + 6 + CGFloat(i) * 20, y: topBar.minY + 4, width: 16, height: 13)
                    ctx.fill(
                        RoundedRectangle(cornerRadius: 2.5).path(in: card),
                        with: .color((i == 2 ? accentBlue : Color.gray.opacity(0.45)).opacity(barSlide))
                    )
                }
            }

            if localT >= 0.9 {
                let isRestored = localT >= 1.85
                let fullRect = isRestored
                    ? CGRect(x: frame.midX - 42, y: frame.minY + 42, width: 84, height: 52)
                    : CGRect(x: frame.minX + 3, y: frame.minY + 40, width: frame.width - 6, height: frame.height - 44)
                ctx.fill(RoundedRectangle(cornerRadius: 6).path(in: fullRect), with: .color(accentBlue.opacity(isRestored ? 0.22 : 0.15)))
                ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: fullRect), with: .color(accentBlue.opacity(0.75)), lineWidth: 1)

                if localT >= 1.55 && localT <= 2.1 {
                    let dbl = (localT - 1.55) / 0.55
                    let pulseR = 4.0 + CGFloat(dbl) * 14.0
                    let ringC = CGRect(x: fullRect.midX - pulseR, y: fullRect.minY + 5 - pulseR, width: pulseR * 2, height: pulseR * 2)
                    ctx.stroke(Circle().path(in: ringC), with: .color(successGreen.opacity(1.0 - dbl)), lineWidth: 1.4)
                }
                drawMiniPointer(ctx: ctx, at: CGPoint(x: isRestored ? fullRect.midX : topBar.midX, y: isRestored ? (fullRect.minY + 5) : topBar.midY))
            } else {
                let ptrY = frame.midY + 12 - CGFloat(pushP) * (frame.midY + 12 - topBar.midY)
                drawMiniPointer(ctx: ctx, at: CGPoint(x: topBar.midX, y: ptrY))
            }
        }
    }

    private func drawMiniPointer(ctx: GraphicsContext, at pt: CGPoint) {
        let dot = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
        ctx.fill(Circle().path(in: dot), with: .color(.white))
        ctx.stroke(Circle().path(in: dot), with: .color(.black.opacity(0.45)), lineWidth: 1.1)
    }
}
