import iRingCore
import AppKit
import Combine
import SwiftUI

// MARK: - Onboarding Audio & Haptics

@MainActor
private final class OnboardingAudioFeedback {
    static let shared = OnboardingAudioFeedback()

    private var activeSounds: [ObjectIdentifier: NSSound] = [:]

    private init() {}

    func playStepAdvance(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Tink.aiff", volume: 0.08, holdDuration: 0.25)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playOptionSelect(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Tink.aiff", volume: 0.11, holdDuration: 0.25)
        }
        performHaptic(.alignment, enabled: hapticsEnabled)
    }

    func playUnlock(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Pop.aiff", volume: 0.18, holdDuration: 0.45)
        }
        performHaptic(.generic, enabled: hapticsEnabled)
    }

    func playFinale(soundEnabled: Bool, hapticsEnabled: Bool) {
        if soundEnabled {
            playSound(path: "/System/Library/Sounds/Glass.aiff", volume: 0.24, holdDuration: 0.75)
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

                // Soft central core flash
                if t < 0.45 {
                    let coreFade = sin((t / 0.45) * .pi)
                    let coreR = 14 + easeOut * 16
                    let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
                    ctx.fill(
                        Circle().path(in: coreRect),
                        with: .color(Color.white.opacity(0.28 * coreFade))
                    )
                }

                // Primary expanding ring
                let r1 = 10.0 + easeOut * 92.0
                let rect1 = CGRect(x: center.x - r1, y: center.y - r1, width: r1 * 2, height: r1 * 2)
                let alpha1 = (1.0 - t) * 0.88
                ctx.stroke(
                    Circle().path(in: rect1),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.cyan.opacity(alpha1),
                            accent.opacity(alpha1),
                            Color.indigo.opacity(alpha1 * 0.85)
                        ]),
                        startPoint: CGPoint(x: rect1.minX, y: rect1.minY),
                        endPoint: CGPoint(x: rect1.maxX, y: rect1.maxY)
                    ),
                    lineWidth: max(1.0, 3.6 * (1.0 - t * 0.7))
                )

                // Secondary inner echo wave
                if secondaryT > 0 {
                    let r2 = 8.0 + easeSecondary * 60.0
                    let rect2 = CGRect(x: center.x - r2, y: center.y - r2, width: r2 * 2, height: r2 * 2)
                    let alpha2 = (1.0 - secondaryT) * 0.55
                    ctx.stroke(
                        Circle().path(in: rect2),
                        with: .color(Color.white.opacity(alpha2)),
                        lineWidth: max(0.8, 2.2 * (1.0 - secondaryT * 0.6))
                    )
                }

                // 18 radial starlight sparks
                let sparkCount = 18
                for i in 0..<sparkCount {
                    let angle = (Double(i) / Double(sparkCount)) * .pi * 2.0 + Double(i % 2) * 0.08
                    let dist = 12.0 + easeOut * (72.0 + Double((i * 19) % 26))
                    let sx = center.x + cos(angle) * dist
                    let sy = center.y + sin(angle) * dist
                    let sparkSize = (i % 3 == 0 ? 4.4 : 2.8) * (1.0 - t * 0.72)
                    let sparkAlpha = (1.0 - pow(t, 1.4)) * 0.92
                    let sparkRect = CGRect(x: sx - sparkSize / 2, y: sy - sparkSize / 2, width: sparkSize, height: sparkSize)
                    let sparkColor = (i % 2 == 0) ? Color.cyan : Color.white
                    ctx.fill(Circle().path(in: sparkRect), with: .color(sparkColor.opacity(sparkAlpha)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 5-Layer Onboarding Flow

private enum OnboardingStep: Int, CaseIterable {
    case welcome = 0
    case permission = 1
    case feelAndLook = 2
    case pickApps = 3
    case tryTrio = 4
}

private enum OnboardingDevicePreset: String, CaseIterable {
    case trackpad
    case mouse
}

public struct OnboardingPermissionView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    public var onDismiss: () -> Void

    @State private var currentStep: OnboardingStep = .welcome
    @State private var navForward: Bool = true
    @State private var selectedDevice: OnboardingDevicePreset = .trackpad
    @State private var selectedTheme: DynamicIslandTheme = .obsidian
    @State private var allInstalledApps: [StageAppItem] = []
    @State private var searchQuery: String = ""

    // Step 1 permission auto-advance state
    @State private var permissionUnlocked: Bool = false
    @State private var hasChosenDevicePreset: Bool = false

    // Step 4 live sandbox baselines & completion flags
    @State private var baselineAppRingCount: Int = 0
    @State private var baselineSplitRingCount: Int = 0
    @State private var baselineCursorIslandCount: Int = 0
    @State private var triedAppRing: Bool = false
    @State private var triedSplitRing: Bool = false
    @State private var triedCursorIsland: Bool = false

    // Step 4 Finale Ceremony
    @State private var isFinishing: Bool = false
    @State private var finaleStartDate: Date = .distantPast
    @State private var finaleWorkItem: DispatchWorkItem? = nil
    @State private var emblemStartDate: Date = Date()

    public init(coordinator: StageCoordinator, onDismiss: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onDismiss = onDismiss
    }

    private var soundEnabled: Bool { coordinator.settings.cursorIslandSoundEffects }
    private var hapticsEnabled: Bool { coordinator.settings.radialHapticsEnabled }

    public var body: some View {
        ZStack {
            let rimColors: [Color] = (colorScheme == .dark)
                ? [Color.white.opacity(0.18), Color.white.opacity(0.05)]
                : [Color.white.opacity(0.32), Color.white.opacity(0.08)]
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Group {
                        if colorScheme == .dark {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(Color(red: 0.06, green: 0.07, blue: 0.10).opacity(0.36))
                        }
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: rimColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )

            if isFinishing {
                finaleCeremonyView
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                VStack(spacing: 0) {
                    progressHeader
                        .padding(.top, 18)
                        .padding(.bottom, 8)

                    ZStack {
                        stepContentView
                            .id(currentStep)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: navForward ? .trailing : .leading).combined(with: .opacity),
                                    removal: .move(edge: navForward ? .leading : .trailing).combined(with: .opacity)
                                )
                            )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 28)

                    footerNavigation
                        .padding(.horizontal, 28)
                        .padding(.bottom, 22)
                        .padding(.top, 10)
                }
            }
        }
        .frame(width: 560, height: 460)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear {
            emblemStartDate = Date()
            permissionUnlocked = coordinator.isAccessibilityTrusted
            hasChosenDevicePreset = false
            selectedDevice = (coordinator.settings.radialTrigger == .middleClickDrag) ? .mouse : .trackpad
            selectedTheme = coordinator.settings.dynamicIslandTheme
            loadAppsCatalog()
        }
        .task(id: currentStep) {
            guard currentStep == .permission, !permissionUnlocked else { return }
            while !Task.isCancelled && currentStep == .permission && !permissionUnlocked {
                if AXWindowController.isAccessibilityTrusted(promptIfNeeded: false) {
                    handlePermissionGranted()
                    break
                }
                try? await Task.sleep(for: .milliseconds(650))
            }
        }
        .onDisappear {
            finaleWorkItem?.cancel()
            finaleWorkItem = nil
        }
        .onChange(of: coordinator.isAccessibilityTrusted) { _, trusted in
            guard currentStep == .permission, !permissionUnlocked, trusted else { return }
            handlePermissionGranted()
        }
        .onChange(of: coordinator.onboardingAppRingSummonCount) { _, newValue in
            guard currentStep == .tryTrio, !triedAppRing, newValue > baselineAppRingCount else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                triedAppRing = true
            }
            OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }
        .onChange(of: coordinator.onboardingSplitRingSummonCount) { _, newValue in
            guard currentStep == .tryTrio, !triedSplitRing, newValue > baselineSplitRingCount else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                triedSplitRing = true
            }
            OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }
        .onChange(of: coordinator.onboardingCursorIslandSummonCount) { _, newValue in
            guard currentStep == .tryTrio, !triedCursorIsland, newValue > baselineCursorIslandCount else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                triedCursorIsland = true
            }
            OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        }
    }

    // MARK: - Header & Navigation

    private var progressHeader: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.rawValue) { step in
                let isCurrent = step == currentStep
                let isPast = step.rawValue < currentStep.rawValue
                Capsule(style: .continuous)
                    .fill(
                        isCurrent
                            ? AnyShapeStyle(Color.accentColor)
                            : (isPast ? AnyShapeStyle(Color.accentColor.opacity(0.5)) : AnyShapeStyle(Color.primary.opacity(0.14)))
                    )
                    .frame(width: isCurrent ? 22 : 9, height: 5)
                    .animation(.spring(response: 0.35, dampingFraction: 0.82), value: currentStep)
            }
        }
    }

    @ViewBuilder
    private var stepContentView: some View {
        switch currentStep {
        case .welcome:
            welcomeLayerView
        case .permission:
            permissionLayerView
        case .feelAndLook:
            feelAndLookLayerView
        case .pickApps:
            pickAppsLayerView
        case .tryTrio:
            tryTrioLayerView
        }
    }

    private var footerNavigation: some View {
        HStack(spacing: 12) {
            if currentStep != .welcome {
                Button(L10n.t("上一步", "Back")) {
                    goBack()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Spacer()

            switch currentStep {
            case .welcome:
                Button(L10n.t("开始体验", "Get Started")) {
                    let target: OnboardingStep = coordinator.isAccessibilityTrusted ? .feelAndLook : .permission
                    moveTo(target, forward: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

            case .permission:
                Button(L10n.t("稍后再说", "Skip for Now")) {
                    moveTo(.feelAndLook, forward: true)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                if permissionUnlocked {
                    Button(L10n.t("继续", "Continue")) {
                        moveTo(.feelAndLook, forward: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(L10n.t("已开启？重启生效", "Restart App")) {
                        coordinator.relaunchSelf()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button(L10n.t("前往系统设置授权", "Open System Settings")) {
                        coordinator.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }

            case .feelAndLook:
                Button(L10n.t("下一步", "Continue")) {
                    if !coordinator.settings.hasCompletedOnboarding && !hasChosenDevicePreset {
                        applyDevicePreset(selectedDevice)
                    }
                    moveTo(.pickApps, forward: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

            case .pickApps:
                Button(L10n.t("下一步 - 上手试一试", "Next - Try It Live")) {
                    prepareSandboxBaselines()
                    moveTo(.tryTrio, forward: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

            case .tryTrio:
                let allTried = triedAppRing && triedSplitRing && triedCursorIsland
                Button(allTried ? L10n.t("全部掌握 - 开启 iRing ✨", "All Set - Launch iRing ✨") : L10n.t("完成引导", "Finish Setup")) {
                    triggerFinaleCeremony()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Layer 1: Welcome

    private var welcomeLayerView: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 4)

            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSince(emblemStartDate)
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let breathe = 1.0 + sin(t * 2.1) * 0.045

                    // Ambient glow
                    let glowR: CGFloat = 52 * breathe
                    let glowRect = CGRect(x: center.x - glowR, y: center.y - glowR, width: glowR * 2, height: glowR * 2)
                    ctx.fill(
                        Circle().path(in: glowRect),
                        with: .radialGradient(
                            Gradient(colors: [Color.accentColor.opacity(0.28), Color.cyan.opacity(0.08), .clear]),
                            center: center,
                            startRadius: 4,
                            endRadius: glowR
                        )
                    )

                    // Outer orbital ring
                    let outerR: CGFloat = 38 * breathe
                    let outerRect = CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
                    ctx.stroke(
                        Circle().path(in: outerRect),
                        with: .linearGradient(
                            Gradient(colors: [Color.cyan, Color.accentColor, Color.indigo]),
                            startPoint: CGPoint(x: outerRect.minX, y: outerRect.minY),
                            endPoint: CGPoint(x: outerRect.maxX, y: outerRect.maxY)
                        ),
                        lineWidth: 2.5
                    )

                    // 3 orbiting capability nodes
                    for i in 0..<3 {
                        let angle = t * 0.9 + Double(i) * (.pi * 2.0 / 3.0)
                        let nx = center.x + cos(angle) * outerR
                        let ny = center.y + sin(angle) * outerR
                        let dotRect = CGRect(x: nx - 4.5, y: ny - 4.5, width: 9, height: 9)
                        ctx.fill(Circle().path(in: dotRect), with: .color(i == 0 ? .cyan : (i == 1 ? .white : .indigo)))
                    }
                }
                .overlay(
                    Image(systemName: "cursorarrow.rays")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.primary)
                )
            }
            .frame(width: 112, height: 112)

            VStack(spacing: 8) {
                Text(L10n.t("在光标处，管理一切", "Manage Everything at Your Cursor"))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)

                Text(L10n.t(
                    "无需把鼠标甩回屏幕边缘。应用切换、窗口分屏与桌面 Dock，\n在光标所在之处即召即走。",
                    "No more trekking to screen edges. Switch apps, tile windows,\nand summon your Dock right beneath your pointer."
                ))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
            }

            HStack(spacing: 10) {
                trioPill(icon: "circle.hexagongrid.fill", title: L10n.t("切应用", "Switch Apps"), color: .blue)
                trioPill(icon: "rectangle.split.2x2.fill", title: L10n.t("排窗口", "Tile Windows"), color: .indigo)
                trioPill(icon: "capsule.fill", title: L10n.t("召浮岛", "Cursor Island"), color: .cyan)
            }
            .padding(.top, 4)

            Spacer(minLength: 4)
        }
    }

    private func trioPill(icon: String, title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    // MARK: - Layer 2: Permission

    private var permissionLayerView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .fill((permissionUnlocked ? Color.green : Color.accentColor).opacity(0.14))
                    .frame(width: 82, height: 82)
                    .scaleEffect(permissionUnlocked ? 1.08 : 1.0)
                    .animation(.spring(response: 0.4, dampingFraction: 0.65), value: permissionUnlocked)

                Image(systemName: permissionUnlocked ? "checkmark.seal.fill" : "hand.raised.shield.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(permissionUnlocked ? Color.green : Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }

            VStack(spacing: 8) {
                Text(permissionUnlocked
                    ? L10n.t("辅助功能权限已就绪", "Accessibility Permission Ready")
                    : L10n.t("让 iRing 在光标处接管窗口", "Let iRing Manage Windows at Your Cursor"))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)

                Text(permissionUnlocked
                    ? L10n.t("一切就绪，即将进入手感与外观定制。", "All set! Moving into feel & appearance setup.")
                    : L10n.t(
                        "开启「辅助功能」权限后，iRing 才能响应全局手势与快捷键，\n并为你精准移动与分屏任意应用窗口。",
                        "Accessibility access lets iRing listen for global gestures\nand move or tile windows cleanly across your screens."
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            if !permissionUnlocked {
                VStack(alignment: .leading, spacing: 8) {
                    permissionStepRow(num: "1", text: L10n.t("点击下方「前往系统设置授权」打开隐私与安全性", "Click \"Open System Settings\" below"))
                    permissionStepRow(num: "2", text: L10n.t("在辅助功能列表中找到并打开「iRing」开关", "Toggle on \"iRing\" in the Accessibility list"))
                    permissionStepRow(num: "3", text: L10n.t("授权后将自动进入下一步（如未识别可点击重启生效）", "Auto-continues once granted (or click Restart App)"))
                }
                .padding(14)
                .frame(maxWidth: 430, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                )
            }

            Spacer(minLength: 8)
        }
    }

    private func permissionStepRow(num: String, text: String) -> some View {
        HStack(spacing: 10) {
            Text(num)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.88))
        }
    }

    // MARK: - Layer 3: Feel & Look

    private var feelAndLookLayerView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("挑选你的操作手感与视觉气质", "Tune Your Input Feel & Visual Style"))
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                Text(L10n.t("所选即生效，屏幕顶部的灵动岛也会实时响应。", "Changes apply immediately — watch the live Dynamic Island update."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("主要输入设备", "Primary Input Device"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    devicePresetCard(
                        preset: .trackpad,
                        icon: "hand.point.up.braille.fill",
                        title: L10n.t("触控板为主", "Trackpad First"),
                        badge: L10n.t("推荐 MacBook", "MacBook"),
                        detail: L10n.t("按住左 ⌥ 呼出圆环 / ⌥+Space 召浮岛", "Hold Left ⌥ for Ring / ⌥+Space for Island")
                    )

                    devicePresetCard(
                        preset: .mouse,
                        icon: "computermouse.fill",
                        title: L10n.t("外接鼠标为主", "Mouse First"),
                        badge: L10n.t("中键 + 右键", "Mid + Right"),
                        detail: L10n.t("按住中键呼圆环 / 轻点右键召浮岛", "Hold Middle for Ring / Tap Right for Island")
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("双岛材质", "Island Material"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    themePreviewCard(
                        theme: .obsidian,
                        title: L10n.t("曜石黑", "Obsidian"),
                        subtitle: L10n.t("深邃沉浸，高对比聚焦", "Deep matte black, high contrast")
                    )

                    themePreviewCard(
                        theme: .appleGlass,
                        title: L10n.t("液态玻璃", "Liquid Glass"),
                        subtitle: L10n.t("半透高光，原生果味通透", "Translucent glass, specular edge")
                    )
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private func devicePresetCard(
        preset: OnboardingDevicePreset,
        icon: String,
        title: String,
        badge: String,
        detail: String
    ) -> some View {
        let isSelected = selectedDevice == preset
        return Button {
            hasChosenDevicePreset = true
            selectedDevice = preset
            applyDevicePreset(preset)
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (isSelected ? Color.accentColor : Color.primary).opacity(0.12),
                            in: Capsule(style: .continuous)
                        )
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.6 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private func themePreviewCard(
        theme: DynamicIslandTheme,
        title: String,
        subtitle: String
    ) -> some View {
        let isSelected = selectedTheme == theme
        return Button {
            selectedTheme = theme
            coordinator.updateSettings { $0.dynamicIslandTheme = theme }
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    LinearGradient(
                        colors: theme == .obsidian
                            ? [Color.black.opacity(0.92), Color(white: 0.14)]
                            : [Color.cyan.opacity(0.28), Color.blue.opacity(0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    HStack(spacing: 6) {
                        ForEach(0..<4, id: \.self) { idx in
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(theme == .obsidian ? Color.white.opacity(0.22 - Double(idx) * 0.02) : Color.white.opacity(0.55))
                                .frame(width: 14, height: 14)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        theme == .obsidian
                            ? AnyShapeStyle(Color.black.opacity(0.88))
                            : AnyShapeStyle(.ultraThinMaterial),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(theme == .obsidian ? 0.16 : 0.45), lineWidth: 0.8)
                    )
                }
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.6 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Layer 4: Pick Core Apps

    private var pickAppsLayerView: some View {
        let pinnedIDs = Set(coordinator.apps.map(\.bundleIdentifier))
        let runningIDs = Set(coordinator.runningRegularApps.map(\.bundleIdentifier))
        let filteredApps = displayedCatalogApps(runningIDs: runningIDs)
        let ringCount = coordinator.apps.filter(\.pinInRing).count

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("放入你最常用的 4–8 个核心应用", "Pick 4–8 Everyday Apps"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                    Text(L10n.t(
                        "核心高频进圆环与灵动岛，临时开启的 App 会自动跟在浮岛后方，无需全盘导入。",
                        "Pin your essentials here; temporary running apps automatically join the Island."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("搜索已安装应用…", "Search installed apps…"), text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                Button {
                    let result = coordinator.importSystemDockApps(replaceIslandList: false)
                    if result.addedOrUpdated > 0 {
                        OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    } else {
                        OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    }
                } label: {
                    Label(L10n.t("复制系统 Dock", "Copy Dock"), systemImage: "dock.arrow.down.rectangle")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    let added = coordinator.addCurrentlyRunningRegularApps(limit: 6)
                    if added > 0 {
                        OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    } else {
                        OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
                    }
                } label: {
                    Label(L10n.t("智能导入当前运行", "Import Running"), systemImage: "wand.and.stars")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(filteredApps) { item in
                        let isSelected = pinnedIDs.contains(item.bundleIdentifier)
                        let isRunning = runningIDs.contains(item.bundleIdentifier)
                        appPickTile(item: item, isSelected: isSelected, isRunning: isRunning)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 205)

            HStack(spacing: 8) {
                Label(
                    L10n.t("已固定 \(coordinator.apps.count) 个（圆环极高频 \(ringCount) 个）", "Pinned \(coordinator.apps.count) (\(ringCount) in Ring)"),
                    systemImage: "sparkles"
                )
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

                if ringCount > 8 {
                    Text(L10n.t("（建议精简至 ≤8 个以保盲划手感）", "(≤8 recommended for muscle memory)"))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                Spacer()
            }
        }
        .padding(.top, 2)
    }

    private func appPickTile(item: StageAppItem, isSelected: Bool, isRunning: Bool) -> some View {
        Button {
            if isSelected {
                coordinator.removeApp(bundleID: item.bundleIdentifier)
            } else {
                coordinator.addApp(item, pinInIsland: true, pinInRing: true)
            }
            OnboardingAudioFeedback.shared.playOptionSelect(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: coordinator.discovery.icon(for: item))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isRunning {
                        Text(L10n.t("运行中", "Running"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.green)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.65))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.07), lineWidth: isSelected ? 1.2 : 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Layer 5: Interactive Sandbox Trio

    private var tryTrioLayerView: some View {
        let s = coordinator.settings
        let cursorShortcut: String = s.cursorIslandEnabled
            ? (s.effectiveCursorIslandShortcut?.displayString ?? "⌥ Space")
            : L10n.t("已在设置中关闭", "Disabled in Settings")

        let appRingBadge: String = {
            var parts: [String] = []
            switch s.radialKeyboardMode {
            case .modifierHold:
                parts.append(L10n.t("长按 \(shortModifierName(s.radialModifierKey))", "Hold \(shortModifierName(s.radialModifierKey))"))
            case .keyCombo:
                parts.append(s.radialKeyboardShortcut.displayString)
            case .disabled:
                break
            }
            if s.radialTrigger != .disabled {
                parts.append(shortMouseTriggerName(s))
            }
            return parts.isEmpty ? L10n.t("未开启", "Off") : parts.joined(separator: " / ")
        }()

        let optionTab = CustomKeyCombo(keyCode: 48, modifiers: CustomKeyCombo.modOption)
        let optionTabTaken = s.effectiveToggleShortcut == optionTab
            || s.effectiveCursorIslandShortcut == optionTab
            || s.activeRadialKeyboardShortcut == optionTab
            || s.activeSplitRingShortcut == optionTab

        let splitRingBadge: String = {
            var parts: [String] = []
            if !optionTabTaken {
                parts.append(L10n.t("圆环内 Tab / ⌥+Tab", "Tab in Ring / ⌥+Tab"))
            }
            switch s.splitKeyboardMode {
            case .modifierHold:
                parts.append(L10n.t("长按 \(shortModifierName(s.splitModifierKey))", "Hold \(shortModifierName(s.splitModifierKey))"))
            case .keyCombo:
                if let combo = s.activeSplitRingShortcut {
                    parts.append(combo.displayString)
                }
            case .disabled:
                break
            }
            if s.splitMouseTrigger != .disabled {
                parts.append(s.splitMouseTrigger == .customMouse ? s.splitCustomMouseDisplayString : s.splitMouseTrigger.label)
            }
            return parts.isEmpty ? L10n.t("圆环内轻点触发", "Tap in Ring") : parts.joined(separator: " / ")
        }()

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("现在就在光标处试试看", "Try the Trio Right at Your Cursor"))
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                Text(L10n.t("不需要背菜单——直接在这里按下手势，亮起三枚徽章即可随时完成。", "No memorization needed — trigger each gesture right here to light up the cards."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if !coordinator.isAccessibilityTrusted {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Text(L10n.t("尚未授予辅助功能权限，全局按键暂不响应；可先完成引导，稍后在系统设置中开启。", "Accessibility isn't enabled yet, so global triggers won't fire here. You can still finish setup now."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(spacing: 9) {
                sandboxCard(
                    icon: "circle.hexagongrid.fill",
                    color: .blue,
                    title: L10n.t("应用快捷圆环", "App Loop Ring"),
                    shortcut: appRingBadge,
                    instruction: L10n.t("在当前屏幕任意位置呼出高频扇区，朝图标方向轻滑松手即可切应用。", "Summon sectors around your cursor and flick toward an app icon."),
                    unlocked: triedAppRing
                )

                sandboxCard(
                    icon: "rectangle.split.2x2.fill",
                    color: .indigo,
                    title: L10n.t("8 方向分屏圆环", "8-Way Split Ring"),
                    shortcut: splitRingBadge,
                    instruction: L10n.t("按 ⌥+Tab 或按住中键轻点右键，即可原地呼出分屏环，秒切半屏 / 四分屏 / 最大化。", "Press ⌥+Tab or hold Middle-Click and tap Right-Click to snap windows into halves, quarters, or maximize."),
                    unlocked: triedSplitRing
                )

                sandboxCard(
                    icon: "capsule.fill",
                    color: .cyan,
                    title: L10n.t("光标岛", "Cursor Island"),
                    shortcut: cursorShortcut,
                    instruction: L10n.t("像 Spotlight 一样把整条桌面 Dock 瞬移到指针旁，支持直接拖拽图标分屏。", "Teleports your full Dock right beside your cursor — click, hover, or drag to split."),
                    unlocked: triedCursorIsland
                )
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func sandboxCard(
        icon: String,
        color: Color,
        title: String,
        shortcut: String,
        instruction: String,
        unlocked: Bool
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill((unlocked ? Color.green : color).opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: unlocked ? "checkmark.circle.fill" : icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(unlocked ? Color.green : color)
                    .contentTransition(.symbolEffect(.replace))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(shortcut)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(unlocked ? Color.green : color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (unlocked ? Color.green : color).opacity(0.12),
                            in: Capsule(style: .continuous)
                        )
                    Spacer()
                    if unlocked {
                        Text(L10n.t("已点亮", "Tried"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                }
                Text(instruction)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(
            unlocked ? Color.green.opacity(0.08) : Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(unlocked ? Color.green.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: unlocked ? 1.3 : 0.7)
        )
        .animation(.spring(response: 0.36, dampingFraction: 0.75), value: unlocked)
    }

    // MARK: - Finale Ceremony

    private var finaleCeremonyView: some View {
        TimelineView(.animation) { context in
            let elapsed = max(0, context.date.timeIntervalSince(finaleStartDate))
            let t = min(1.0, elapsed / 0.85)
            let ease = 1.0 - pow(1.0 - t, 3.0)

            ZStack {
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2 - 14)

                    // Expanding luminous orbital ring
                    let r = 24.0 + ease * 155.0
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    let alpha = (1.0 - t * 0.85) * 0.85
                    ctx.stroke(
                        Circle().path(in: rect),
                        with: .linearGradient(
                            Gradient(colors: [Color.cyan.opacity(alpha), Color.accentColor.opacity(alpha), Color.indigo.opacity(alpha)]),
                            startPoint: CGPoint(x: rect.minX, y: rect.minY),
                            endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                        ),
                        lineWidth: max(1.0, 3.5 * (1.0 - t * 0.6))
                    )

                    // 24 radial light sparks
                    for i in 0..<24 {
                        let angle = (Double(i) / 24.0) * .pi * 2.0
                        let dist = 18.0 + ease * (110.0 + Double((i * 23) % 46))
                        let sx = center.x + cos(angle) * dist
                        let sy = center.y + sin(angle) * dist
                        let dotR = (i % 3 == 0 ? 4.2 : 2.6) * (1.0 - t * 0.6)
                        let dotAlpha = (1.0 - pow(t, 1.5)) * 0.9
                        let dotRect = CGRect(x: sx - dotR / 2, y: sy - dotR / 2, width: dotR, height: dotR)
                        ctx.fill(Circle().path(in: dotRect), with: .color((i % 2 == 0 ? Color.cyan : Color.white).opacity(dotAlpha)))
                    }
                }

                VStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.cyan, .accentColor, .indigo],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .scaleEffect(0.85 + ease * 0.25)

                    Text(L10n.t("一切就绪，光标即一切", "All Ready. Your Cursor Rules."))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .opacity(min(1.0, t * 2.4))
                }
            }
        }
    }

    // MARK: - Actions & Helpers

    private func moveTo(_ step: OnboardingStep, forward: Bool) {
        navForward = forward
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            currentStep = step
        }
        OnboardingAudioFeedback.shared.playStepAdvance(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
    }

    private func goBack() {
        switch currentStep {
        case .welcome:
            break
        case .permission:
            moveTo(.welcome, forward: false)
        case .feelAndLook:
            let backStep: OnboardingStep = coordinator.isAccessibilityTrusted ? .welcome : .permission
            moveTo(backStep, forward: false)
        case .pickApps:
            moveTo(.feelAndLook, forward: false)
        case .tryTrio:
            moveTo(.pickApps, forward: false)
        }
    }

    private func handlePermissionGranted() {
        permissionUnlocked = true
        coordinator.refreshRuntimeInfo()
        OnboardingAudioFeedback.shared.playUnlock(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
            if currentStep == .permission {
                moveTo(.feelAndLook, forward: true)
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

    private func shortMouseTriggerName(_ s: StageSettings) -> String {
        switch s.radialTrigger {
        case .middleClickDrag: return L10n.t("中键拖动", "Middle-Drag")
        case .optionMiddleClick: return L10n.t("⌥+中键", "⌥+Middle")
        case .optionRightDrag: return L10n.t("⌥+右键", "⌥+Right")
        case .customMouse: return s.customMouseTriggerDisplayString
        case .disabled: return L10n.t("关闭", "Off")
        }
    }

    private func applyDevicePreset(_ preset: OnboardingDevicePreset) {
        coordinator.updateSettings { s in
            switch preset {
            case .trackpad:
                s.inputControlMode = .trackpad
                s.radialTrigger = .optionRightDrag
                s.radialKeyboardMode = .modifierHold
                s.radialModifierKey = .leftOption
                s.splitKeyboardMode = .disabled
                s.splitRingHotkeyEnabled = false
                s.splitMouseTrigger = .disabled
                s.ringScrollResizeEnabled = true
            case .mouse:
                s.inputControlMode = .mouse
                s.radialTrigger = .middleClickDrag
                s.radialKeyboardMode = .modifierHold
                s.radialModifierKey = .leftOption
                s.splitKeyboardMode = .disabled
                s.splitRingHotkeyEnabled = false
                s.splitMouseTrigger = .disabled
                s.ringScrollResizeEnabled = true
            }
        }
    }

    private func loadAppsCatalog() {
        let selfID = Bundle.main.bundleIdentifier ?? ""
        let initialRunning = coordinator.runningRegularApps
        let initialPinned = coordinator.apps
        let discoveryService = coordinator.discovery
        mergeCatalog(running: initialRunning, pinned: initialPinned, installed: [], selfID: selfID)

        Task.detached(priority: .userInitiated) {
            let scanned = discoveryService.scanAllInstalledApps()
            await MainActor.run {
                mergeCatalog(running: coordinator.runningRegularApps, pinned: coordinator.apps, installed: scanned, selfID: selfID)
            }
        }
    }

    private func mergeCatalog(
        running: [StageAppItem],
        pinned: [StageAppItem],
        installed: [StageAppItem],
        selfID: String
    ) {
        var seen = Set<String>([selfID, "com.iring.mac"])
        var merged: [StageAppItem] = []

        for list in [running, pinned, installed] {
            for item in list where !seen.contains(item.bundleIdentifier) {
                seen.insert(item.bundleIdentifier)
                merged.append(item)
            }
        }
        allInstalledApps = merged
    }

    private func displayedCatalogApps(runningIDs: Set<String>) -> [StageAppItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [StageAppItem]
        if trimmed.isEmpty {
            base = allInstalledApps
        } else {
            base = allInstalledApps.filter {
                $0.displayName.lowercased().contains(trimmed) || $0.bundleIdentifier.lowercased().contains(trimmed)
            }
        }
        let pinnedIDs = Set(coordinator.apps.map(\.bundleIdentifier))
        return base.sorted { lhs, rhs in
            let lRun = runningIDs.contains(lhs.bundleIdentifier)
            let rRun = runningIDs.contains(rhs.bundleIdentifier)
            if lRun != rRun { return lRun }
            let lPin = pinnedIDs.contains(lhs.bundleIdentifier)
            let rPin = pinnedIDs.contains(rhs.bundleIdentifier)
            if lPin != rPin { return lPin }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private func prepareSandboxBaselines() {
        baselineAppRingCount = coordinator.onboardingAppRingSummonCount
        baselineSplitRingCount = coordinator.onboardingSplitRingSummonCount
        baselineCursorIslandCount = coordinator.onboardingCursorIslandSummonCount
        triedAppRing = false
        triedSplitRing = false
        triedCursorIsland = false
    }

    private func triggerFinaleCeremony() {
        guard !isFinishing else { return }
        finaleStartDate = Date()
        withAnimation(.easeOut(duration: 0.22)) {
            isFinishing = true
        }
        OnboardingAudioFeedback.shared.playFinale(soundEnabled: soundEnabled, hapticsEnabled: hapticsEnabled)

        finaleWorkItem?.cancel()
        let work = DispatchWorkItem { [coordinator, onDismiss] in
            coordinator.updateSettings { $0.hasCompletedOnboarding = true }
            onDismiss()
            OnboardingFinaleRippleController.playAtCursor(accent: .accentColor)
            coordinator.playOnboardingGreetingOnIsland()
        }
        finaleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }
}
