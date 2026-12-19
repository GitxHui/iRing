import iRingCore
import AppKit
import Combine
import ServiceManagement
import SwiftUI

// MARK: - Onboarding Window Presentation Mode

public enum OnboardingWindowPresentationMode: Equatable, Sendable {
    case centeredStartCard
    case accessibilityGuide(CGPoint?)
    case floatingCoachCapsule
    case centeredFinaleCard

    public var preferredSize: CGSize {
        switch self {
        case .centeredStartCard:
            return CGSize(width: 528, height: 422)
        case .accessibilityGuide:
            return AccessibilityDragGuide.size
        case .floatingCoachCapsule:
            return CGSize(width: 422, height: 156)
        case .centeredFinaleCard:
            return CGSize(width: 444, height: 316)
        }
    }
}

// MARK: - Design Tokens (Absorbed Apple Action Discipline + Linear Dark Ladder)

private enum OnboardingCraftTokens {
    static func accentBlue(dark: Bool) -> Color { iRingDesignTokens.actionBlue(dark: dark) }
    static func successGreen(dark: Bool) -> Color { iRingDesignTokens.successGreen(dark: dark) }
    static func shellSurface(dark: Bool) -> Color { iRingDesignTokens.shellSurface(dark: dark) }
    static func recessedStage(dark: Bool) -> Color { iRingDesignTokens.recessedCanvas(dark: dark) }
    static func cardSurface(dark: Bool) -> Color { iRingDesignTokens.cardSurface(dark: dark) }
    static func keycapSurface(dark: Bool, pressed: Bool) -> Color { iRingDesignTokens.keycapSurface(dark: dark, pressed: pressed) }
    static func hairline(dark: Bool) -> Color { iRingDesignTokens.hairline(dark: dark) }
    static func topCatchLight(dark: Bool) -> LinearGradient { iRingDesignTokens.topCatchLight(dark: dark) }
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
    case start, ringPractice, cursorIslandPractice, splitPractice, dragSplitPractice, edgeIslandTour, finale

    var presentationMode: OnboardingWindowPresentationMode {
        switch self {
        case .start: return .centeredStartCard
        case .finale: return .centeredFinaleCard
        case .ringPractice, .splitPractice, .cursorIslandPractice, .edgeIslandTour, .dragSplitPractice:
            return .floatingCoachCapsule
        }
    }

    var progress: String {
        "\(rawValue) / \(Self.finale.rawValue - 1)"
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
    @State private var showDeviceSwitch = false

    @State private var guidePlacement: AccessibilityDragGuide.Placement?
    @State private var selectedDevice: OnboardingDevicePreset = .trackpad
    @State private var launchAtLoginEnabled: Bool = false

    // Baseline telemetry snapshots
    @State private var baseAppRingSwitch: Int = 0
    @State private var baseSplitRingComplete: Int = 0
    @State private var baseCursorIslandSummon: Int = 0
    @State private var baseCursorIslandHover: Int = 0
    @State private var baseEdgeDragSnap: Int = 0
    @State private var baseSlotFill: Int = 0

    // Sub-check completion states
    @State private var doneAppRingSwitch: Bool = false
    @State private var doneSplitRingSnap: Bool = false
    @State private var didShowCursorDemo = false
    @State private var doneCursorIslandWake: Bool = false
    @State private var showingTopGesture = false
    @State private var dragReplay = 0
    @State private var doneDragEdgeSnap: Bool = false
    @State private var doneSlotFill: Bool = false

    // Pending transitions and demos
    @State private var isViewAlive: Bool = false
    @State private var pendingAdvanceWork: DispatchWorkItem? = nil
    @State private var scheduledDemoWork: DispatchWorkItem? = nil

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

    private var practicingSplit: Bool { currentStep == .splitPractice }
    private var accentBlue: Color { OnboardingCraftTokens.accentBlue(dark: isDark) }
    private var successGreen: Color { OnboardingCraftTokens.successGreen(dark: isDark) }
    private var soundEnabled: Bool { coordinator.settings.cursorIslandSoundEffects }
    private var hapticsEnabled: Bool { coordinator.settings.radialHapticsEnabled }

    public var body: some View {
        let mode = guidePlacement.map { OnboardingWindowPresentationMode.accessibilityGuide($0.origin) } ?? currentStep.presentationMode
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

            ZStack {
                switch currentStep {
                case .start:
                    if let placement = guidePlacement {
                        AccessibilityDragGuide(
                            accent: accentBlue,
                            placement: placement,
                            move: { guidePlacement = $0 },
                            reopen: openAccessibilityGuide,
                            back: { guidePlacement = nil }
                        )
                    } else if coordinator.isAccessibilityTrusted {
                        startCardView
                    } else {
                        accessibilityWelcome
                    }
                case .ringPractice, .splitPractice:
                    coachContainer(
                        stepTitle: practicingSplit ? L10n.t("用圆环分屏", "Tile a window") : L10n.t("快捷圆环", "Loop"),
                        stageKind: practicingSplit ? .splitRing : .ring,
                        rightColumn: { ringPracticeColumn }
                    )
                case .cursorIslandPractice:
                    coachContainer(
                        stepTitle: L10n.t("光标 Dock", "Cursor Dock"),
                        stageKind: .cursorIsland,
                        rightColumn: { cursorIslandPracticeColumn }
                    )
                case .edgeIslandTour:
                    coachContainer(
                        stepTitle: L10n.t("边缘 Dock", "Edge Dock"),
                        stageKind: .edgeIsland,
                        rightColumn: { edgeIslandTourColumn }
                    )
                case .dragSplitPractice:
                    coachContainer(
                        stepTitle: doneDragEdgeSnap && coordinator.settings.splitAutoFillEnabled
                            ? L10n.t("填满另一侧", "Fill the other half") : L10n.t("拖窗分屏", "Drag to Tile"),
                        stageKind: showingTopGesture && !doneDragEdgeSnap ? .topBar :
                            .drag(fill: coordinator.settings.splitAutoFillEnabled, snapped: doneDragEdgeSnap),
                        rightColumn: { dragSplitPracticeColumn }
                    )
                case .finale:
                    finaleCardView
                }
            }
            .id(currentStep)
            .transition(.opacity)
        }
        .frame(width: targetSize.width, height: targetSize.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: currentStep)
        .preferredColorScheme(isDark ? .dark : .light)
        .onAppear {
            isViewAlive = true
            selectedDevice = coordinator.settings.inputControlMode == .mouse ? .mouse : .trackpad
            launchAtLoginEnabled = coordinator.settings.launchAtLogin
            _ = coordinator.bootstrapOnboardingAppsIfNeeded()
            captureBaselines()
            if coordinator.isAccessibilityTrusted { inputMonitor.start() }
            onPresentationModeChange(currentStep.presentationMode)
        }
        .onDisappear {
            isViewAlive = false
            cancelAllScheduledOnboardingTasks()
            inputMonitor.stop()
            coordinator.stopAllOnboardingShowcases()
        }
        .task(id: currentStep) {
            showDeviceSwitch = false
            let offerSwitch = currentStep == .ringPractice || currentStep == .splitPractice || currentStep == .cursorIslandPractice
            let hintTime = ProcessInfo.processInfo.systemUptime + 8

            // Recheck both grant and revocation while the walkthrough is visible.
            while !Task.isCancelled {
                coordinator.refreshAccessibilityTrust()
                if offerSwitch && !showDeviceSwitch && ProcessInfo.processInfo.systemUptime >= hintTime {
                    showDeviceSwitch = true
                }
                try? await Task.sleep(for: .milliseconds(550))
            }
        }
        .onChange(of: guidePlacement) { _, _ in
            onPresentationModeChange(mode)
        }
        .onChange(of: coordinator.isAccessibilityTrusted) { _, trusted in
            if trusted {
                guidePlacement = nil
                inputMonitor.start()
                OnboardingAudioFeedback.shared.playStepCheck(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
            } else {
                inputMonitor.stop()
                cancelAllScheduledOnboardingTasks()
                coordinator.stopAllOnboardingShowcases()
                if currentStep != .start {
                    didShowCursorDemo = false
                    doneAppRingSwitch = false
                    doneSplitRingSnap = false
                    doneCursorIslandWake = false
                    showingTopGesture = false
                    doneDragEdgeSnap = false
                    doneSlotFill = false
                    currentStep = .start
                    onPresentationModeChange(.centeredStartCard)
                }
            }
        }
        .onChange(of: coordinator.onboardingAppRingSwitchCount) { _, newVal in
            guard currentStep == .ringPractice, !doneAppRingSwitch, newVal > baseAppRingSwitch else { return }
            markCheck { doneAppRingSwitch = true }
            scheduleAutoAdvance(delay: 0.55, from: .ringPractice)
        }
        .onChange(of: coordinator.onboardingSplitRingCompleteCount) { _, newVal in
            guard currentStep == .splitPractice, !doneSplitRingSnap, newVal > baseSplitRingComplete else { return }
            markCheck { doneSplitRingSnap = true }
            scheduleAutoAdvance(delay: 0.55, from: .splitPractice)
        }
        .onChange(of: coordinator.onboardingCursorIslandSummonCount) { _, count in
            guard currentStep == .cursorIslandPractice, count > baseCursorIslandSummon,
                  !didShowCursorDemo, !reduceMotion, coordinator.isCursorIslandVisible else { return }
            showCursorDemo()
        }
        .onChange(of: coordinator.onboardingCursorIslandHoverCount) { _, newVal in
            guard currentStep == .cursorIslandPractice,
                  !doneCursorIslandWake,
                  coordinator.onboardingCursorIslandSummonCount > baseCursorIslandSummon,
                  newVal > baseCursorIslandHover
            else { return }
            markCheck { doneCursorIslandWake = true }
            if !coordinator.onboardingCursorIslandShowcaseActive {
                scheduleAutoAdvance(delay: 0.8, from: .cursorIslandPractice)
            }
        }
        .onChange(of: coordinator.onboardingCursorIslandShowcaseActive) { _, playing in
            guard currentStep == .cursorIslandPractice, !playing, doneCursorIslandWake else { return }
            scheduleAutoAdvance(delay: 0.55, from: .cursorIslandPractice)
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
    }

    // MARK: - Step 1: Compact Centered Start Card

    private var accessibilityWelcome: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [accentBlue.opacity(0.20), .clear], center: .center, startRadius: 10, endRadius: 100))
                    .frame(width: 200, height: 200)
                Circle()
                    .stroke(accentBlue.opacity(0.24), lineWidth: 1)
                    .frame(width: 148, height: 148)
                ForEach(0..<6, id: \.self) { index in
                    let angle = Double(index) * .pi / 3
                    Image(systemName: ["safari.fill", "message.fill", "calendar", "folder.fill", "terminal.fill", "music.note"][index])
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accentBlue)
                        .frame(width: 34, height: 34)
                        .background(OnboardingCraftTokens.cardSurface(dark: isDark), in: Circle())
                        .overlay(Circle().strokeBorder(OnboardingCraftTokens.hairline(dark: isDark)))
                        .shadow(color: .black.opacity(0.07), radius: 4, y: 2)
                        .offset(x: 74 * cos(angle), y: 74 * sin(angle))
                }
                OnboardingAppLogoView().frame(width: 84, height: 84)
            }
            .accessibilityHidden(true)

            Text(L10n.t("欢迎使用 iRing", "Welcome to iRing"))
                .font(.system(size: 26, weight: .semibold))
                .tracking(-0.6)
            Text(L10n.t("开启辅助功能，让 iRing 切换应用、排列窗口。",
                        "Allow Accessibility access to switch apps and arrange windows."))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 9)

            Button(action: openAccessibilityGuide) {
                HStack(spacing: 7) {
                    Text(L10n.t("打开系统设置", "Open System Settings"))
                    Image(systemName: "arrow.up.forward")
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .frame(height: 38)
                .background(accentBlue, in: Capsule())
            }
            .buttonStyle(OnboardingPressButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 25)

            Button(L10n.t("跳过引导", "Skip walkthrough")) {
                finishOnboardingAndClose(openSettingsAfter: false)
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.top, 14)
        }
    }

    private func openAccessibilityGuide() {
        // A bare SwiftPM executable cannot be dragged into the application list.
        let canDrag = Bundle.main.bundleURL.pathExtension == "app"
        coordinator.requestAccessibilityPermission(promptIfNeeded: !canDrag)
        if canDrag && !coordinator.isAccessibilityTrusted {
            guidePlacement = AccessibilityDragGuide.settingsPlacement() ?? .init()
        }
    }

    private var startCardView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(successGreen)
                Text(L10n.t("辅助功能已开启", "Accessibility enabled")).foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium))

            Text(L10n.t("你常用哪种设备？", "How do you use your Mac?"))
                .font(.system(size: 25, weight: .semibold))
                .padding(.top, 12)

            HStack(spacing: 14) {
                deviceChoiceCard(
                    preset: .trackpad, icon: "laptopcomputer",
                    title: L10n.t("键盘与触控板", "Keyboard & Trackpad"),
                    detail: coordinator.settings.binding(for: .loop).label
                )
                deviceChoiceCard(
                    preset: .mouse, icon: "computermouse",
                    title: L10n.t("鼠标", "Mouse"),
                    detail: coordinator.settings.hasCompletedOnboarding ? coordinator.settings.mouseBinding(for: .loop).label : L10n.t("按住鼠标中键", "Hold the middle button")
                )
            }
            .padding(.top, 26)

            Button {
                applyDevicePreset(selectedDevice)
                advanceStep(fromAffirmedPractice: true)
            } label: {
                Text(L10n.t("开始练习", "Start Practice"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 26)
                    .frame(height: 38)
                    .background(accentBlue, in: Capsule())
            }
            .buttonStyle(OnboardingPressButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 30)

            Button(L10n.t("跳过练习", "Skip Practice")) {
                finishOnboardingAndClose(openSettingsAfter: false)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.top, 14)
        }
        .padding(.horizontal, 40)
    }

    private func deviceChoiceCard(
        preset: OnboardingDevicePreset,
        icon: String,
        title: String,
        detail: String
    ) -> some View {
        let isSelected = selectedDevice == preset
        return Button {
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                selectedDevice = preset
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 31, weight: .regular))
                    .foregroundStyle(isSelected ? accentBlue : .secondary)
                    .frame(height: 40)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 134)
            .background(
                isSelected ? accentBlue.opacity(isDark ? 0.14 : 0.06) : OnboardingCraftTokens.cardSurface(dark: isDark),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? accentBlue : OnboardingCraftTokens.hairline(dark: isDark),
                                  lineWidth: isSelected ? 1.5 : 0.8)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(accentBlue)
                        .padding(12)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(OnboardingPressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Practice panel

    private func coachContainer<RightContent: View>(
        stepTitle: String,
        stageKind: OnboardingMicroStageKind,
        @ViewBuilder rightColumn: () -> RightContent
    ) -> some View {
        HStack(spacing: 18) {
            VStack(spacing: 0) {
                OnboardingMicroStageView(
                    kind: stageKind,
                    edge: coordinator.settings.islandPosition,
                    isDark: isDark,
                    accentBlue: accentBlue,
                    successGreen: successGreen,
                    reduceMotion: reduceMotion
                )
                .id(stageKind)
                .id(dragReplay)
                .accessibilityHidden(true)

                stageDemoButton
                    .padding(.bottom, 10)
            }
            .frame(width: 152, height: 128)
            .background(
                OnboardingCraftTokens.recessedStage(dark: isDark),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(OnboardingCraftTokens.hairline(dark: isDark), lineWidth: 0.8)
            )

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(stepTitle)
                        .font(.system(size: 17, weight: .semibold))
                    Text(currentStep.progress)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button(currentStep == .edgeIslandTour ? L10n.t("完成练习", "Finish") : L10n.t("下一步", "Next")) {
                        advanceStep(fromAffirmedPractice: currentStep == .edgeIslandTour)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accentBlue)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.vertical, 5)
                }

                rightColumn()
                if showDeviceSwitch {
                    rescueDeviceSwitchChip
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 14)
        .padding(.trailing, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Practice instructions

    private var ringPracticeColumn: some View {
        let split = practicingSplit
        let completed = split ? doneSplitRingSnap : doneAppRingSwitch
        let mouse = selectedDevice == .mouse
        let s = coordinator.settings
        let action: ShortcutAction = split ? .split : .loop
        let directMouse = s.mouseBinding(for: action)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if mouse && directMouse != .off {
                    Text(L10n.t("按住", "Hold"))
                    liveKeycapBadge(label: directMouse.label, isPressed: inputMonitor.middleMousePressed)
                } else if mouse && split && s.radialTrigger != .disabled {
                    Text(L10n.t("按住", "Hold"))
                    liveKeycapBadge(label: shortMouseTriggerName(s), isPressed: inputMonitor.middleMousePressed)
                    Text(L10n.t("再按", "then"))
                    liveKeycapBadge(label: "Tab", isPressed: inputMonitor.tabPressed)
                } else {
                    switch s.binding(for: action) {
                    case .hold(let key):
                        Text(L10n.t("按住", "Hold"))
                        liveKeycapBadge(label: shortModifierName(key), isPressed: inputMonitor.optionPressed)
                    case .key(.optionTab):
                        Text(L10n.t("按住", "Hold"))
                        liveKeycapBadge(label: "⌥", isPressed: inputMonitor.optionPressed)
                        Text(L10n.t("再按", "then"))
                        liveKeycapBadge(label: "Tab", isPressed: inputMonitor.tabPressed)
                    case .key(let combo):
                        Text(L10n.t("按住", "Hold"))
                        liveKeycapBadge(label: combo.displayString, isPressed: false)
                    case .off, .numbers:
                        Text(L10n.t("未设置快捷键，可跳过。", "No shortcut set. You can skip."))
                    }
                }
            }
            .font(.system(size: 14))
            if completed {
                Label(split ? L10n.t("已分屏", "Window tiled") : L10n.t("已切换应用", "App switched"),
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(successGreen)
            } else {
                Text(split
                     ? L10n.t("指向一个布局，松开即可分屏。", "Point to a layout and release.")
                     : L10n.t("指向一个应用，松开即可切换。", "Point to an app and release."))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 14))
    }

    private var cursorIslandPracticeColumn: some View {
        let s = coordinator.settings
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if !s.cursorIslandEnabled {
                    Text(L10n.t("光标 Dock 已关闭，可在「设置」里开启。", "Cursor Dock is off. Enable it in Settings."))
                } else if selectedDevice == .mouse && s.mouseBinding(for: .cursorDock) == .chord {
                    liveKeycapBadge(label: shortMouseTriggerName(s), isPressed: inputMonitor.middleMousePressed)
                    Text("+")
                    liveKeycapBadge(label: L10n.t("点按右键", "Right-click"), isPressed: inputMonitor.rightMousePressed)
                } else if selectedDevice == .mouse && s.mouseBinding(for: .cursorDock) != .off {
                    liveKeycapBadge(label: s.mouseBinding(for: .cursorDock).label, isPressed: false)
                } else if let shortcut = s.effectiveCursorIslandShortcut {
                    Text(L10n.t("按下", "Press"))
                    if shortcut == .optionSpace {
                        liveKeycapBadge(label: "⌥", isPressed: inputMonitor.optionPressed)
                        Text("+")
                        liveKeycapBadge(label: L10n.t("空格", "Space"), isPressed: inputMonitor.spacePressed)
                    } else {
                        liveKeycapBadge(label: shortcut.displayString, isPressed: false)
                    }
                } else {
                    Text(L10n.t("从菜单栏打开光标 Dock。", "Open Cursor Dock from the menu bar."))
                }
            }

            HStack(spacing: 8) {
                if coordinator.onboardingCursorIslandShowcaseActive {
                    Text(s.quickQuitCode == nil ? L10n.t("拖出图标即可分屏", "Drag an icon to tile")
                         : L10n.t("拖拽分屏 · \(s.quickQuitKey) 退出应用", "Drag to tile · \(s.quickQuitKey) to quit"))
                        .foregroundStyle(.secondary)
                } else if doneCursorIslandWake {
                    Label(L10n.t("已选中应用", "App selected"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(successGreen)
                } else if s.cursorIslandEnabled {
                    Text(L10n.t("将指针移到应用图标上。", "Point to an app icon."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 14))
        .onDisappear { coordinator.stopCursorIslandOnboardingShowcase() }
    }

    private var edgeIslandTourColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            let side = coordinator.settings.islandPosition.label
            Text(L10n.t("将指针移到屏幕\(side)即可展开。", "Move to the \(side.lowercased()) edge to reveal the Dock."))
                .font(.system(size: 14))
            Text(L10n.t("可在「设置」中开启或关闭。", "Turn it on or off in Settings."))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .onAppear {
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

    private var dragSplitPracticeColumn: some View {
        let s = coordinator.settings
        return VStack(alignment: .leading, spacing: 12) {
            if !s.windowDragSnapEnabled {
                Text(L10n.t("拖窗分屏已关闭，可在「设置」里开启。", "Drag to Tile is off. Enable it in Settings."))
            } else if doneSlotFill || (doneDragEdgeSnap && !s.splitAutoFillEnabled) {
                Label(L10n.t("分屏完成", "Windows tiled"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(successGreen)
            } else if doneDragEdgeSnap {
                Text(L10n.t("在另一侧选一个应用，填满空位。", "Choose an app for the other half."))
            } else if s.windowDragSnapTopBarEnabled {
                dragHint("rectangle.lefthalf.filled", L10n.t("拖到侧边，松手占半屏", "Drag to a side to tile"), active: !showingTopGesture)
                dragHint("menubar.arrow.up.rectangle", L10n.t("拖到顶部中央，选择布局", "Drag to the top for layouts"), active: showingTopGesture)
            } else {
                Text(L10n.t("拖住标题栏，贴到屏幕一侧松手。", "Drag the title bar to either side and release."))
            }
        }
        .font(.system(size: 14))
        .task(id: dragReplay) {
            guard !reduceMotion, s.windowDragSnapEnabled, s.windowDragSnapTopBarEnabled else { return }
            do {
                try await Task.sleep(for: .seconds(DragSnapDemo.edgeDuration))
                guard canPreviewTopBar else { return }
                showingTopGesture = true
                try await Task.sleep(for: .seconds(DragSnapDemo.barDelay))
                guard canPreviewTopBar else { return }
                coordinator.previewTopSnapBarForOnboarding(duration: DragSnapDemo.barDuration)
            } catch { return } // Leaving the step or replaying cancels both cues.
        }
        .onDisappear { coordinator.stopTopSnapBarOnboardingShowcase() }
    }

    private var canPreviewTopBar: Bool {
        isViewAlive && currentStep == .dragSplitPractice && !doneDragEdgeSnap
            && coordinator.isAccessibilityTrusted && !coordinator.isExternalWindowDragActive
            && coordinator.settings.windowDragSnapEnabled && coordinator.settings.windowDragSnapTopBarEnabled
    }

    private func dragHint(_ icon: String, _ text: String, active: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(active ? accentBlue : Color.secondary)
            Text(text).foregroundStyle(active ? Color.primary : Color.secondary)
        }
        .fontWeight(active ? .medium : .regular)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
    }

    private func showCursorDemo() {
        guard coordinator.isAccessibilityTrusted, coordinator.settings.cursorIslandEnabled else { return }
        didShowCursorDemo = true
        pendingAdvanceWork?.cancel()
        coordinator.previewCursorIslandDemoForOnboarding(duration: coordinator.settings.quickQuitCode == nil ? 2.5 : 4.9)
    }

    @ViewBuilder
    private var stageDemoButton: some View {
        switch currentStep {
        case .cursorIslandPractice where coordinator.settings.cursorIslandEnabled:
            demoButton(didShowCursorDemo ? L10n.t("再看一遍", "Replay") : L10n.t("查看演示", "Watch Demo"),
                       running: coordinator.onboardingCursorIslandShowcaseActive, action: showCursorDemo)
        case .edgeIslandTour:
            demoButton(L10n.t("再看一遍", "Replay"), running: coordinator.onboardingEdgeIslandHighlightActive) {
                coordinator.pulseEdgeIslandForOnboarding()
            }
        case .dragSplitPractice where coordinator.settings.windowDragSnapEnabled && !doneDragEdgeSnap:
            if !reduceMotion {
                demoButton(L10n.t("再看一遍", "Replay"), running: false) {
                    coordinator.stopTopSnapBarOnboardingShowcase()
                    showingTopGesture = false
                    dragReplay += 1
                }
            } else if coordinator.settings.windowDragSnapTopBarEnabled {
                demoButton(L10n.t("演示顶部布局栏", "Show Snap Bar"), running: coordinator.onboardingTopBarShowcaseActive) {
                    guard canPreviewTopBar else { return }
                    coordinator.previewTopSnapBarForOnboarding(duration: DragSnapDemo.barDuration)
                }
            }
        default: EmptyView()
        }
    }

    private func demoButton(_ title: String, running: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(running ? L10n.t("演示中", "Playing") : title, systemImage: running ? "play.fill" : "play.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(accentBlue)
                .frame(height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(running)
    }

    private var finaleCardView: some View {
        VStack(spacing: 0) {
            OnboardingAppLogoView()
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)

            Text(L10n.t("iRing 已就绪", "iRing is ready"))
                .font(.system(size: 23, weight: .semibold))
                .padding(.top, 12)
            let s = coordinator.settings
            let trigger = selectedDevice == .mouse ? s.mouseBinding(for: .loop).label : s.binding(for: .loop).label
            Text(L10n.t("快捷圆环 · \(trigger)", "Loop · \(trigger)"))
                .foregroundStyle(.secondary)
                .font(.system(size: 14))
                .padding(.top, 6)

            Toggle(isOn: Binding(
                get: { launchAtLoginEnabled },
                set: { enabled in
                    launchAtLoginEnabled = enabled
                    coordinator.updateSettings { $0.launchAtLogin = enabled }
                }
            )) {
                Text(L10n.t("登录时启动 iRing", "Open iRing at login"))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.top, 24)

            HStack(spacing: 18) {
                Button(L10n.t("打开设置", "Open Settings")) {
                    finishOnboardingAndClose(openSettingsAfter: true)
                }
                .buttonStyle(.link)
                Spacer()
                Button {
                    finishOnboardingAndClose(openSettingsAfter: false)
                } label: {
                    Text(L10n.t("完成", "Done"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .frame(height: 36)
                        .background(accentBlue, in: Capsule())
                }
                .buttonStyle(OnboardingPressButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 30)
        }
        .padding(.horizontal, 32)
    }

    // MARK: - Small Reusable Coach Building Blocks

    private func liveKeycapBadge(label: String, isPressed: Bool) -> some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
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

    private var rescueDeviceSwitchChip: some View {
        Button {
            let next: OnboardingDevicePreset = (selectedDevice == .trackpad) ? .mouse : .trackpad
            selectedDevice = next
            applyDevicePreset(next)
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        } label: {
            Text(
                selectedDevice == .trackpad
                    ? L10n.t("改用鼠标", "Use mouse")
                    : L10n.t("改用触控板", "Use trackpad")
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

    private func captureBaselines() {
        baseAppRingSwitch = coordinator.onboardingAppRingSwitchCount
        baseSplitRingComplete = coordinator.onboardingSplitRingCompleteCount
        baseCursorIslandSummon = coordinator.onboardingCursorIslandSummonCount
        baseCursorIslandHover = coordinator.onboardingCursorIslandHoverCount
        baseEdgeDragSnap = coordinator.onboardingEdgeDragSnapCount
        baseSlotFill = coordinator.onboardingSlotFillCount
    }

    private func markCheck(_ update: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            update()
        }
        OnboardingAudioFeedback.shared.playStepCheck(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
    }

    private func checkDragSplitPracticeComplete() {
        guard doneDragEdgeSnap && (doneSlotFill || !coordinator.settings.splitAutoFillEnabled) else { return }
        scheduleAutoAdvance(delay: 0.55, from: .dragSplitPractice)
    }

    private func cancelAllScheduledOnboardingTasks() {
        pendingAdvanceWork?.cancel()
        pendingAdvanceWork = nil
        scheduledDemoWork?.cancel()
        scheduledDemoWork = nil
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

        if currentStep == .cursorIslandPractice && coordinator.isCursorIslandVisible {
            coordinator.onCursorIslandDismissRequested?()
        }
        guard let next = OnboardingStep(rawValue: currentStep.rawValue + 1) else { return }

        if !fromAffirmedPractice {
            OnboardingAudioFeedback.shared.playSkip(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }

        captureBaselines()
        let previousMode = currentStep.presentationMode
        let nextMode = next.presentationMode
        if previousMode != nextMode {
            onPresentationModeChange(nextMode)
        }

        showDeviceSwitch = false
        currentStep = next

        if next == .finale {
            OnboardingAudioFeedback.shared.playFinale(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
            if !reduceMotion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    guard isViewAlive, currentStep == .finale else { return }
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
        onDismiss()
        if openSettingsAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                onOpenSettings()
            }
        }
    }

    private func applyDevicePreset(_ preset: OnboardingDevicePreset) {
        coordinator.updateSettings { s in
            s.applyInputControlMode(preset == .trackpad ? .trackpad : .mouse)
            // Revisiting the guide must never replace an existing shortcut.
            if !s.hasCompletedOnboarding && (s.radialTrigger == .middleClickDrag || s.radialTrigger == .optionRightDrag) {
                s.setMouseBinding(preset == .trackpad ? .optionRight : .middle, for: .loop)
            }
        }
    }

    private func shortModifierName(_ key: RadialModifierKey) -> String {
        switch key {
        case .leftOption: return L10n.t("左侧 ⌥", "Left ⌥")
        case .leftControl: return L10n.t("左 ⌃", "Left ⌃")
        case .fnKey: return "Fn"
        case .rightOption: return L10n.t("右 ⌥", "Right ⌥")
        case .rightCommand: return L10n.t("右 ⌘", "Right ⌘")
        case .controlOption: return "⌃+⌥"
        }
    }

    private func shortMouseTriggerName(_ settings: StageSettings) -> String {
        switch settings.radialTrigger {
        case .middleClickDrag: return L10n.t("鼠标中键", "Middle")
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

// MARK: - Practice illustrations

// The miniature and desktop overlays follow the same sequence.
enum DragSnapDemo {
    static let edgeDuration = 4.4
    static let barDelay = 1.15
    static let barDuration = 4.75
    static let stages: [(delay: TimeInterval, zone: DisplayGeometry.WindowSnapZone)] = [
        (0.55, .leftTwoThirds), (1.90, .fullScreen), (3.35, .topLeftQuarter)
    ]
}

private enum OnboardingMicroStageKind: Hashable {
    case ring, splitRing
    case cursorIsland
    case edgeIsland
    case drag(fill: Bool, snapped: Bool), topBar
}

private struct OnboardingMicroStageView: View {
    @State private var startDate = Date()
    let kind: OnboardingMicroStageKind
    let edge: DockEdgePosition
    let isDark: Bool
    let accentBlue: Color
    let successGreen: Color
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startDate))
            let cycle = reduceMotion ? 1.4 : elapsed.truncatingRemainder(dividingBy: 4.5)
            Canvas { ctx, size in
                switch kind {
                case .ring, .splitRing:
                    drawRingStage(ctx: ctx, size: size, t: cycle)
                case .cursorIsland:
                    drawCursorIslandStage(ctx: ctx, size: size, t: cycle)
                case .edgeIsland:
                    var rotated = ctx
                    let angle: Double
                    switch edge {
                    case .top: angle = 0
                    case .bottom: angle = .pi
                    case .left: angle = -.pi / 2
                    case .right: angle = .pi / 2
                    }
                    let bounds = edge.isVertical ? CGSize(width: size.height, height: size.width) : size
                    rotated.translateBy(x: size.width / 2, y: size.height / 2)
                    rotated.rotate(by: .radians(angle))
                    rotated.translateBy(x: -bounds.width / 2, y: -bounds.height / 2)
                    drawEdgeIslandStage(ctx: rotated, size: bounds, t: cycle)
                case .drag, .topBar:
                    drawDragAndTopBarStage(ctx: ctx, size: size, t: elapsed)
                }
            }
        }
    }

    private func drawRingStage(ctx: GraphicsContext, size: CGSize, t: Double) {
        let center = CGPoint(x: size.width * 0.50, y: size.height * 0.50)
        let split = kind == .splitRing
        let localT = t.truncatingRemainder(dividingBy: 2.25)
        let ringRadius: CGFloat = min(size.width, size.height) * 0.29
        let appear = min(1.0, localT / 0.25)
        let scale = 0.86 + 0.14 * (1.0 - pow(1.0 - appear, 3.0))

        if split {
            let desktop = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 20)
            let half = CGRect(x: desktop.minX + 3, y: desktop.minY + 3, width: desktop.width * 0.48, height: desktop.height - 6)
            ctx.fill(RoundedRectangle(cornerRadius: 6).path(in: half), with: .color(accentBlue.opacity(0.22)))
            ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: half), with: .color(accentBlue.opacity(0.85)), lineWidth: 1.2)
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
        let selectedIdx = split ? 4 : 1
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
                with: .color(split ? (isSel ? accentBlue : Color.gray.opacity(0.45)) : nodeColors[i].opacity(isSel ? 1.0 : 0.72))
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
        let islandW: CGFloat = 58 + (frame.width - 66) * CGFloat(expand)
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
        // A single desktop coordinate space keeps the pointer on the title bar while dragging.
        var scene = ctx
        scene.translateBy(x: (size.width - 136) / 2, y: (size.height - 80) / 2)
        let desktop = CGRect(x: 0, y: 0, width: 136, height: 80)
        let outline = RoundedRectangle(cornerRadius: 8).path(in: desktop)
        scene.clip(to: outline)
        scene.fill(outline, with: .linearGradient(
            Gradient(colors: [accentBlue.opacity(0.16), Color.indigo.opacity(0.06)]),
            startPoint: .zero, endPoint: CGPoint(x: 136, y: 80)
        ))
        let initial = CGRect(x: 36, y: 24, width: 64, height: 44)
        let left = CGRect(x: 4, y: 4, width: 62, height: 72)
        let right = left.offsetBy(dx: 66, dy: 0)
        let neutral: Color = isDark ? .white : .black

        func ease(_ value: Double, _ start: Double, _ duration: Double) -> CGFloat {
            let x = CGFloat(min(1, max(0, (value - start) / duration)))
            return x * x * (3 - 2 * x)
        }
        func blend(_ a: CGRect, _ b: CGRect, _ p: CGFloat) -> CGRect {
            CGRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
                   width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
        }
        func box(_ rect: CGRect, _ color: Color, _ radius: CGFloat = 5) {
            scene.fill(RoundedRectangle(cornerRadius: radius).path(in: rect), with: .color(color))
        }
        func window(_ rect: CGRect, _ tint: Color, opacity: Double = 1) {
            guard opacity > 0 else { return }
            scene.opacity = opacity
            box(rect.offsetBy(dx: 0, dy: 1.5), .black.opacity(0.13))
            box(rect, isDark ? Color(white: 0.21) : .white)
            box(rect.insetBy(dx: 1, dy: 1), tint.opacity(isDark ? 0.28 : 0.13), 4)
            box(CGRect(x: rect.minX + 1, y: rect.minY + 1, width: rect.width - 2, height: 9), tint.opacity(0.23), 3)
            for (i, color) in [Color.red, .orange, .green].enumerated() {
                box(CGRect(x: rect.minX + 4 + CGFloat(i) * 5, y: rect.minY + 4, width: 3, height: 3), color, 1.5)
            }
            box(CGRect(x: rect.minX + 6, y: rect.minY + 16, width: rect.width * 0.50, height: 3), tint.opacity(0.68))
            if rect.height >= 28 {
                box(CGRect(x: rect.minX + 6, y: rect.minY + 23, width: rect.width * 0.72, height: 2), neutral.opacity(0.14))
            }
            scene.opacity = 1
        }
        func preview(_ rect: CGRect, opacity: Double) {
            let shape = RoundedRectangle(cornerRadius: 5).path(in: rect)
            scene.fill(shape, with: .color(accentBlue.opacity(0.24 * opacity)))
            scene.stroke(shape, with: .color(accentBlue.opacity(opacity)), lineWidth: 1.4)
        }

        var pointer = CGPoint(x: 68, y: 29)
        var held = false
        switch kind {
        case .drag(let fill, let snapped):
            let time = reduceMotion || snapped ? 2.25 : t
            let drag = ease(time, 0.35, 0.95)
            let release = ease(time, 1.60, 0.34)
            let choose = ease(time, 2.88, 0.35)
            let reset = ease(time, 3.88, DragSnapDemo.edgeDuration - 3.88)
            pointer.x -= 64 * drag
            held = time > 0.24 && time < 1.60
            let dragged = initial.offsetBy(dx: -64 * drag, dy: 0)
            let snap = blend(dragged, left, release)
            preview(left, opacity: ease(time, 1.08, 0.22) * (1 - release))
            window(blend(snap, initial, reset), accentBlue)
            if fill {
                let row = CGRect(x: 75, y: 30, width: 52, height: 20)
                let reveal = ease(time, 1.93, 0.20) * (1 - choose)
                box(row, (isDark ? Color(white: 0.23) : .white).opacity(reveal), 9)
                for (index, color) in [Color.orange, .green, .indigo].enumerated() {
                    box(CGRect(x: 80 + 15 * index, y: 34, width: 12, height: 12), color.opacity(reveal), 3)
                }
                pointer.x += 97 * ease(time, 2.07, 0.72)
                pointer.y += 11 * ease(time, 2.26, 0.50)
                held = held || (time > 2.78 && time < 2.92)
                window(blend(row, right, choose), successGreen, opacity: choose * (1 - reset))
            }
            pointer.x += (68 - pointer.x) * reset
            pointer.y += (29 - pointer.y) * reset

        case .topBar:
            let barTime = t - DragSnapDemo.barDelay
            let drag = ease(t, 0.20, 0.95)
            let release = ease(barTime, DragSnapDemo.barDuration - 0.2, 0.4)
            held = drag > 0 && release == 0
            pointer.y -= 26 * drag
            let reveal = ease(barTime, 0, 0.24) * (1 - release)
            let bar = CGRect(x: 5, y: 5 - 28 * (1 - reveal), width: 126, height: 24)
            let cards = DisplayGeometry.topSnapBarCards
            var target = initial
            // Follow the very same tiles, in the same order, as the desktop overlay.
            for cue in DragSnapDemo.stages {
                guard let index = cards.firstIndex(where: { $0.tiles.contains { $0.zone == cue.zone } }),
                      let tile = cards[index].tiles.first(where: { $0.zone == cue.zone }) else { continue }
                let move = ease(barTime, cue.delay - 0.30, 0.30)
                let rect = tile.normalizedRect
                let x = bar.minX + 5 + CGFloat(index) * 24 + 20 * rect.midX
                let y = 10 + 14 * rect.midY
                pointer.x += (x - pointer.x) * move
                pointer.y += (y - pointer.y) * move
                if barTime >= cue.delay {
                    target = CGRect(x: 4 + 128 * rect.minX, y: 4 + 72 * rect.minY,
                                    width: 128 * rect.width, height: 72 * rect.height)
                }
            }
            let active = DragSnapDemo.stages.last { barTime >= $0.delay }
            if let active { preview(target, opacity: ease(barTime, active.delay, 0.18) * (1 - release)) }
            window(blend(initial.offsetBy(dx: 0, dy: -26 * drag), target, release), accentBlue,
                   opacity: 1 - 0.62 * reveal)
            if reveal > 0 {
                box(bar, isDark ? Color(white: 0.22) : .white, 7)
                for (index, card) in cards.enumerated() {
                    for tile in card.tiles {
                        let n = tile.normalizedRect
                        let rect = CGRect(x: bar.minX + 5 + CGFloat(index) * 24 + 20 * n.minX,
                                          y: bar.minY + 5 + 14 * n.minY, width: 20 * n.width, height: 14 * n.height)
                        box(rect.insetBy(dx: 0.55, dy: 0.55), tile.zone == active?.zone ? accentBlue : neutral.opacity(0.19), 1.5)
                    }
                }
            }
            pointer.x += (target.midX - pointer.x) * release
            pointer.y += (target.minY + 5 - pointer.y) * release
        default: return
        }
        scene.stroke(outline, with: .color(neutral.opacity(0.16)), lineWidth: 1.5)
        if held {
            scene.fill(Circle().path(in: CGRect(x: pointer.x - 8, y: pointer.y - 8, width: 16, height: 16)),
                       with: .color(accentBlue.opacity(0.32)))
        }
        var arrow = Path()
        arrow.move(to: .zero)
        arrow.addLine(to: CGPoint(x: 1, y: 12))
        arrow.addLine(to: CGPoint(x: 4.5, y: 8))
        arrow.addLine(to: CGPoint(x: 10, y: 8))
        arrow.closeSubpath()
        scene.translateBy(x: pointer.x, y: pointer.y)
        scene.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        scene.fill(arrow, with: .color(.black))
    }

    private func drawMiniPointer(ctx: GraphicsContext, at pt: CGPoint) {
        let dot = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
        ctx.fill(Circle().path(in: dot), with: .color(.white))
        ctx.stroke(Circle().path(in: dot), with: .color(.black.opacity(0.45)), lineWidth: 1.1)
    }
}
