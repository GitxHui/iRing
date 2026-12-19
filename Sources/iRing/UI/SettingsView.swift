import iRingCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsTab: String, CaseIterable, Identifiable {
    case controls = "controls"
    case dynamicIsland = "dynamic_island"
    case radialRing = "radial_ring"
    case split = "split"
    case general = "general"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .controls: return L10n.t("快捷键与鼠标", "Shortcuts")
        case .dynamicIsland: return "Dock"
        case .radialRing: return L10n.t("快捷圆环", "Loop")
        case .split: return L10n.t("分屏", "Split")
        case .general: return L10n.t("通用", "General")
        }
    }

    var icon: String {
        switch self {
        case .controls: return "command"
        case .dynamicIsland: return "dock.rectangle"
        case .radialRing: return "circle.circle"
        case .split: return "rectangle.split.2x1"
        case .general: return "gearshape"
        }
    }
}

public struct SettingsView: View {
    @ObservedObject var coordinator: StageCoordinator
    @State private var selectedTab: SettingsTab = .controls
    @State private var activeRecorderID: String? = nil
    @State private var systemShortcuts: Set<CustomKeyCombo> = []

    @State private var previewSelectedIndex: Int? = 0
    @State private var previewWedgeDegrees: Double = 0
    @State private var previewBurstUntil: Date = .distantPast
    @State private var previewRingShown: Bool = true
    @State private var previewReplayWork: DispatchWorkItem? = nil

    @State private var showingRingAppPicker: Bool = false
    @State private var hoveredRingIconID: String? = nil
    @State private var dropTargetRingIconID: String? = nil

    public var body: some View {
        let _ = coordinator.settings.language
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .navigationSplitViewColumnWidth(min: 152, ideal: 168, max: 190)
        } detail: {
            detailContent
                .navigationTitle(selectedTab.title)
        }
        .toolbar(removing: .sidebarToggle)
        .onAppear { systemShortcuts = GlobalHotkeyManager.systemShortcuts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            systemShortcuts = GlobalHotkeyManager.systemShortcuts()
        }
        .onChange(of: activeRecorderID) { _, newID in
            coordinator.setHotkeysSuspended(newID != nil)
        }
        .onDisappear {
            activeRecorderID = nil
            coordinator.setHotkeysSuspended(false)
        }
    }

    private var sidebar: some View {
        List(selection: $selectedTab) {
            ForEach(SettingsTab.allCases) { tab in
                Label(tab.title, systemImage: tab.icon)
                    .tag(tab)
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var detailContent: some View {
        Form {
            if !coordinator.isAccessibilityTrusted {
                accessibilityWarningSection
            }

            switch selectedTab {
            case .controls:
                controlsSections
            case .dynamicIsland:
                dynamicIslandSections
            case .radialRing:
                radialRingSections
            case .split:
                splitSections
            case .general:
                generalSections
            }
        }
        .formStyle(.grouped)
    }

    private var accessibilityWarningSection: some View {
        Section {
            accessibilityWarningContent
                .padding(.vertical, 2)
        }
    }

    private var accessibilityWarningContent: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("需要辅助功能权限", "Accessibility Permission Required"))
                    .font(.headline)
                Text(L10n.t(
                    "允许 iRing 切换窗口、分屏和读取未读标记。",
                    "Allow iRing to switch and tile windows and read badges."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.t("打开系统设置", "Open System Settings")) {
                coordinator.requestAccessibilityPermission()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(L10n.t("重启 iRing", "Relaunch iRing")) {
                coordinator.relaunchSelf()
            }
            .controlSize(.small)
        }
    }

    // MARK: - Tab 2: Dynamic Island & Cursor Island

    private var edgeIslandSegmentBinding: Binding<EdgeIslandSegment> {
        Binding(
            get: {
                let s = coordinator.settings
                let zones = StageSettings.sanitizedZones(s.edgeIslandZones)
                guard s.dockShape != .radialOnly, !zones.isEmpty else { return .off }
                if zones == [.pinnedStopped] {
                    return .unlaunched
                }
                return zones.contains(.pinnedStopped) ? .all : .running
            },
            set: { seg in
                coordinator.isStageHidden = false
                switch seg {
                case .off:
                    coordinator.setDockShape(.radialOnly)
                case .unlaunched:
                    coordinator.setDockShape(.dynamicIsland)
                    coordinator.updateSettings {
                        $0.edgeIslandZones = [.pinnedStopped]
                        $0.syncLegacyIslandSourcesFromZones()
                    }
                case .running:
                    coordinator.setDockShape(.dynamicIsland)
                    coordinator.updateSettings {
                        $0.edgeIslandZones = [.pinnedRunning, .transientRunning]
                        $0.syncLegacyIslandSourcesFromZones()
                    }
                case .all:
                    coordinator.setDockShape(.dynamicIsland)
                    coordinator.updateSettings {
                        $0.edgeIslandZones = [.pinnedStopped, .pinnedRunning, .transientRunning]
                        $0.syncLegacyIslandSourcesFromZones()
                    }
                }
            }
        )
    }

    private var cursorIslandSegmentBinding: Binding<CursorIslandSegment> {
        Binding(
            get: {
                let s = coordinator.settings
                let zones = StageSettings.sanitizedZones(s.cursorIslandZones)
                guard s.cursorIslandEnabled, !zones.isEmpty else { return .off }
                return zones.contains(.pinnedStopped) ? .all : .running
            },
            set: { seg in
                switch seg {
                case .off:
                    coordinator.updateSettings { $0.cursorIslandEnabled = false }
                case .running:
                    coordinator.updateSettings {
                        $0.cursorIslandEnabled = true
                        $0.cursorIslandZones = [.pinnedRunning, .transientRunning]
                        $0.syncLegacyIslandSourcesFromZones()
                    }
                case .all:
                    coordinator.updateSettings {
                        $0.cursorIslandEnabled = true
                        $0.cursorIslandZones = [.pinnedStopped, .pinnedRunning, .transientRunning]
                        $0.syncLegacyIslandSourcesFromZones()
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var dynamicIslandSections: some View {
        let hasEdgeIsland = (coordinator.settings.dockShape == .dynamicIsland)
        let showsAppearanceControls = hasEdgeIsland || coordinator.settings.cursorIslandEnabled

        Section(L10n.t("显示方式", "Visibility")) {
            HStack {
                Text(L10n.t("光标 Dock", "Cursor Dock"))
                Spacer()
                Picker(L10n.t("光标 Dock", "Cursor Dock"), selection: cursorIslandSegmentBinding) {
                    ForEach(CursorIslandSegment.allCases) { seg in
                        Text(seg.label).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }

            HStack {
                Text(L10n.t("边缘 Dock", "Edge Dock"))
                Spacer()
                Picker(L10n.t("边缘 Dock", "Edge Dock"), selection: edgeIslandSegmentBinding) {
                    ForEach(EdgeIslandSegment.allCases) { seg in
                        Text(seg.label).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }

            if coordinator.settings.cursorIslandEnabled
                && (coordinator.settings.cursorIslandZones.contains(.pinnedStopped) || coordinator.settings.isSplitIslandsPreset) {
                HStack {
                    Text(L10n.t("图标布局", "Icon Layout"))
                    Spacer()
                    Picker(
                        L10n.t("图标布局", "Icon Layout"),
                        selection: Binding(
                            get: { coordinator.settings.floatingIslandLayoutStyle },
                            set: { style in
                                coordinator.updateSettings { $0.floatingIslandLayoutStyle = style }
                            }
                        )
                    ) {
                        ForEach(FloatingIslandLayoutStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 260)
                }
            }
        }

        if showsAppearanceControls {
            Section(L10n.t("应用列表", "Apps")) {
                IslandsVisualAppsEditor(coordinator: coordinator)
            }

            Section(L10n.t("外观与细节", "Appearance & Details")) {
                IslandThemeCardRow(
                    selectedTheme: coordinator.settings.dynamicIslandTheme,
                    onSelect: { theme in
                        coordinator.updateSettings { $0.dynamicIslandTheme = theme }
                    }
                )

                if coordinator.settings.dynamicIslandTheme == .appleGlass {
                    LiquidGlassClarityRow(coordinator: coordinator)
                }

                Toggle(L10n.t("同步系统 Dock", "Sync with macOS Dock"), isOn: Binding(
                    get: { coordinator.settings.syncWithSystemDock },
                    set: { syncOn in
                        coordinator.updateSettings { $0.syncWithSystemDock = syncOn }
                        if syncOn {
                            coordinator.syncAppearanceFromSystemDockIfEnabled(force: true)
                        }
                    }
                ))

                if !coordinator.settings.syncWithSystemDock {
                    let isMagEnabled = coordinator.settings.magnificationScale > 1.01
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L10n.t("图标大小", "Icon Size"))
                                Spacer()
                                Text("\(Int(coordinator.settings.iconSize)) pt")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { coordinator.settings.iconSize },
                                    set: { val in
                                        coordinator.updateSettings {
                                            $0.iconSize = round(val)
                                            $0.islandCustomWidth = 0
                                            $0.islandCustomHeight = 0
                                        }
                                    }
                                ),
                                in: 28...64,
                                step: 1
                            )
                            .labelsHidden()
                            HStack {
                                Text(L10n.t("小", "Small"))
                                Spacer()
                                Text(L10n.t("大", "Large"))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L10n.t("悬停放大", "Magnification"))
                                Spacer()
                                Text(isMagEnabled ? String(format: "%.2f×", coordinator.settings.magnificationScale) : L10n.t("关闭", "Off"))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { coordinator.settings.magnificationScale },
                                    set: { val in
                                        let snapped = val <= 1.02 ? 1.0 : ((val * 50).rounded() / 50)
                                        coordinator.updateSettings { $0.magnificationScale = snapped }
                                    }
                                ),
                                in: 1.0...1.80,
                                step: 0.02
                            )
                            .labelsHidden()
                            HStack {
                                Text(L10n.t("关闭", "Off"))
                                Spacer()
                                Text(L10n.t("小", "Small"))
                                Spacer()
                                Text(L10n.t("大", "Large"))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 2)
                }

                if hasEdgeIsland {
                    Picker(L10n.t("边缘位置", "Edge Position"), selection: Binding(
                        get: { coordinator.settings.islandPosition },
                        set: { val in coordinator.updateSettings { $0.islandPosition = val } }
                    )) {
                        ForEach(DockEdgePosition.allCases) { pos in
                            Text(pos.label).tag(pos)
                        }
                    }

                    Toggle(L10n.t("固定展开", "Keep Edge Dock Expanded"), isOn: Binding(
                        get: { coordinator.settings.dynamicIslandPinned },
                        set: { val in coordinator.updateSettings { $0.dynamicIslandPinned = val } }
                    ))
                }

                Toggle(L10n.t("未读红点", "Unread Badges"), isOn: Binding(
                    get: { coordinator.settings.showNotificationBadges },
                    set: { val in
                        coordinator.updateSettings { $0.showNotificationBadges = val }
                        coordinator.refreshRuntimeInfo()
                    }
                ))
            }
        }
    }

    // MARK: - Tab 3: Loop Radial Ring

    @ViewBuilder
    private var radialRingSections: some View {
        Section(L10n.t("快捷圆环", "Loop")) {
            unifiedRingWorkbenchCard

            Toggle(L10n.t("显示未启动应用", "Show Unlaunched"), isOn: Binding(
                get: { coordinator.settings.radialAppContent == .pinnedAll },
                set: { showUnlaunched in
                    coordinator.updateSettings {
                        $0.radialAppContent = showUnlaunched ? .pinnedAll : .pinnedRunning
                    }
                }
            ))

            HStack {
                Text(L10n.t("排序", "Order"))
                Spacer()
                Picker(L10n.t("排序", "Order"), selection: Binding(
                    get: { coordinator.settings.radialAppOrderMode },
                    set: { val in coordinator.updateSettings { $0.radialAppOrderMode = val } }
                )) {
                    ForEach(RadialAppOrderMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 220)
            }
        }

        Section(L10n.t("外观与特效", "Appearance & Effects")) {
            Picker(L10n.t("款式", "Style"), selection: Binding(
                get: { coordinator.settings.radialStyle },
                set: { style in
                    previewBurstUntil = Date().addingTimeInterval(0.9)
                    coordinator.updateSettings {
                        $0.radialStyle = style
                        $0.radialThickness = style.defaultThickness
                        $0.radialCornerRatio = style.defaultCornerRatio
                    }
                }
            )) {
                ForEach(LoopRadialStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }

            HStack(spacing: 8) {
                Text(L10n.t("配色", "Color Theme"))
                Spacer()
                Picker(L10n.t("配色", "Color Theme"), selection: Binding(
                    get: { coordinator.settings.radialTheme },
                    set: { val in
                        previewBurstUntil = Date().addingTimeInterval(0.9)
                        coordinator.updateSettings { $0.radialTheme = val }
                    }
                )) {
                    ForEach(LoopAccentTheme.allCases) { theme in
                        Text(theme.label).tag(theme)
                    }
                }
                .labelsHidden()
                .fixedSize()

                if coordinator.settings.radialTheme == .custom {
                    ColorPicker(
                        "",
                        selection: Binding(
                            get: { LoopThemeColors.color(fromHex: coordinator.settings.customRingColorHex) },
                            set: { newColor in
                                previewBurstUntil = Date().addingTimeInterval(0.9)
                                let hex = LoopThemeColors.hexString(from: newColor)
                                coordinator.updateSettings {
                                    $0.customRingColorHex = hex
                                    $0.radialTheme = .custom
                                }
                            }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                }
            }

            Picker(L10n.t("出现方式", "Appear Animation"), selection: Binding(
                get: { coordinator.settings.appearAnimationStyle },
                set: { val in
                    coordinator.updateSettings { $0.appearAnimationStyle = val }
                    replayPreviewAppearAnimation(for: val)
                }
            )) {
                ForEach(AppearAnimationStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }

            Picker(L10n.t("粒子动效", "Particles"), selection: Binding(
                get: { coordinator.settings.radialParticleStyle },
                set: { val in
                    previewBurstUntil = Date().addingTimeInterval(1.6)
                    coordinator.updateSettings {
                        $0.radialParticleStyle = val
                        $0.radialParticleEffects = (val != .off)
                    }
                }
            )) {
                ForEach(LoopParticleStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }

            HStack {
                Text(L10n.t("圆环大小", "Loop Diameter"))
                Slider(
                    value: Binding(
                        get: { coordinator.settings.radialRingDiameter },
                        set: { val in coordinator.updateSettings { $0.radialRingDiameter = round(val) } }
                    ),
                    in: 240...360,
                    step: 4
                )
                Text("\(Int(coordinator.settings.radialRingDiameter)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }

    // MARK: - Tab 4: Split

    @ViewBuilder
    private var splitSections: some View {
        Section(L10n.t("分屏方式", "Split Modes")) {
            VStack(alignment: .leading, spacing: 3) {
                Toggle(L10n.t("拖窗分屏", "Drag to Tile"), isOn: Binding(
                    get: { coordinator.settings.windowDragSnapEnabled },
                    set: { val in coordinator.updateSettings { $0.windowDragSnapEnabled = val } }
                ))
                Text(L10n.t(
                    "拖到屏幕两侧松手。往回拖、按 Esc 或点右键取消。",
                    "Release at either side. Drag back, press Esc or right-click to cancel."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if coordinator.settings.windowDragSnapEnabled {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L10n.t("顶部布局栏", "Top Snap Bar"), isOn: Binding(
                        get: { coordinator.settings.windowDragSnapTopBarEnabled },
                        set: { val in coordinator.updateSettings { $0.windowDragSnapTopBarEnabled = val } }
                    ))
                    Text(L10n.t(
                        "拖到屏幕顶部中央选择布局。双击标题栏空白处退出全屏。",
                        "Drag to the top center for layouts. Double-click an empty title bar area to exit full screen."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Toggle(
                coordinator.settings.inputControlMode == .mouse
                    ? L10n.t("环内滚轮缩放", "Scroll to Resize")
                    : L10n.t("环内双指缩放", "Two-Finger Resize"),
                isOn: Binding(
                    get: { coordinator.settings.ringScrollResizeEnabled },
                    set: { val in coordinator.updateSettings { $0.ringScrollResizeEnabled = val } }
                )
            )
        }

        Section(L10n.t("协同与补位", "Coordination & Auto-Fill")) {
            VStack(alignment: .leading, spacing: 3) {
                Toggle(L10n.t("空侧自动补位", "Auto-Fill Empty Half"), isOn: Binding(
                    get: { coordinator.settings.splitAutoFillEnabled },
                    set: { val in coordinator.updateSettings { $0.splitAutoFillEnabled = val } }
                ))
                Text(L10n.t(
                    "单侧分屏后自动填满另一半空间",
                    "Auto-fills the open half when one side is already split"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Toggle(L10n.t("单窗专注", "Single-Window Focus"), isOn: Binding(
                    get: { coordinator.settings.hideInactiveStagedApps },
                    set: { val in coordinator.updateSettings { $0.hideInactiveStagedApps = val } }
                ))
                Text(L10n.t(
                    "隐藏无关后台窗口，配对分屏双窗保留",
                    "Hides unrelated background windows while keeping split pairs"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if NSScreen.screens.count > 1 {
                Toggle(L10n.t("跨屏应用拉回当前屏", "Pull Cross-Screen Apps"), isOn: Binding(
                    get: { coordinator.settings.pullCrossScreenAppsToIsland },
                    set: { val in
                        coordinator.updateSettings {
                            $0.pullCrossScreenAppsToIsland = val
                            $0.syncLegacyMultiScreenPolicy()
                        }
                    }
                ))
            }
        }
    }

    // MARK: - Tab 5: General

    @ViewBuilder
    private var generalSections: some View {
        Section(L10n.t("基础", "General")) {
            Picker(L10n.t("语言", "Language"), selection: Binding(
                get: { coordinator.settings.language },
                set: { val in coordinator.updateSettings { $0.language = val } }
            )) {
                ForEach(AppLanguage.allCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }

            HStack {
                Text(L10n.t("外观", "Appearance"))
                Spacer()
                Picker(L10n.t("外观", "Appearance"), selection: Binding(
                    get: { coordinator.settings.appearanceMode },
                    set: { val in coordinator.updateSettings { $0.appearanceMode = val } }
                )) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }

            Toggle(L10n.t("登录时启动 iRing", "Open iRing at login"), isOn: Binding(
                get: { coordinator.settings.launchAtLogin },
                set: { val in coordinator.updateSettings { $0.launchAtLogin = val } }
            ))

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L10n.t("隐藏菜单栏图标", "Hide Menu Bar Icon"), isOn: Binding(
                    get: { coordinator.settings.hideMenuBarIcon },
                    set: { val in coordinator.updateSettings { $0.hideMenuBarIcon = val } }
                ))
                if coordinator.settings.hideMenuBarIcon {
                    Text(L10n.t(
                        "右键点按边缘 Dock 或重新打开 iRing 可进入设置。",
                        "Right-click Edge Dock or reopen app for Settings"
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(L10n.t("入门引导", "Walkthrough"))
                Spacer()
                Button(L10n.t("重新体验", "Replay")) {
                    coordinator.onReplayOnboardingRequested?()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        Section(L10n.t("动效与反馈", "Motion & Feedback")) {
            let isCleanMode = coordinator.settings.isCleanModePreset
            let isVividMotion = coordinator.settings.isVividMotionPreset
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("体验预设", "Preset"))
                    Spacer()
                    if !isCleanMode && !isVividMotion {
                        Text(L10n.t("自定义", "Custom"))
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.16)))
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        coordinator.updateSettings { $0.applyVividMotionPreset() }
                    } label: {
                        Label(L10n.t("灵动模式", "Vivid"), systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isVividMotion ? .accentColor : .secondary.opacity(0.35))

                    Button {
                        coordinator.updateSettings { $0.applyCleanModePreset() }
                    } label: {
                        Label(L10n.t("简洁模式", "Clean"), systemImage: "bolt.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isCleanMode ? .accentColor : .secondary.opacity(0.35))
                }

                Text(L10n.t(
                    "简洁模式关闭特效、放大与音效",
                    "Clean Mode turns off effects, magnification & sound"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Toggle(L10n.t("过渡动画", "Transitions"), isOn: Binding(
                get: { !coordinator.settings.animationSpeed.isInstant },
                set: { enabled in coordinator.updateSettings { $0.setAnimationsEnabled(enabled) } }
            ))

            Picker(L10n.t("动画速度", "Animation Speed"), selection: Binding(
                get: { coordinator.settings.preferredAnimationSpeed },
                set: { speed in coordinator.updateSettings { $0.setUnifiedAnimationSpeed(speed) } }
            )) {
                ForEach(AnimationSpeedPreset.speeds) { speed in
                    Text(speed.shortLabel).tag(speed)
                }
            }
            .pickerStyle(.segmented)
            .disabled(coordinator.settings.animationSpeed.isInstant)

            Toggle(L10n.t("静音", "Mute"), isOn: Binding(
                get: { coordinator.settings.isMuted },
                set: { val in coordinator.updateSettings { $0.isMuted = val } }
            ))

            Toggle(L10n.t("触控板触感", "Trackpad Haptics"), isOn: Binding(
                get: { coordinator.settings.radialHapticsEnabled },
                set: { val in coordinator.updateSettings { $0.radialHapticsEnabled = val } }
            ))
        }

        excludedAppsSection

        statusAndDiagnosticsSection
    }

    // MARK: - Controls & Shortcuts

    @ViewBuilder
    private var controlsSections: some View {
        Section(L10n.t("键盘快捷键", "Keyboard Shortcuts")) {
            ForEach(ShortcutAction.allCases, id: \.self) { action in
                ShortcutRow(coordinator: coordinator, action: action, mouse: false, systemShortcuts: systemShortcuts, activeRecorderID: $activeRecorderID)
            }
        }
        Section(L10n.t("鼠标按键", "Mouse Buttons")) {
            ForEach([ShortcutAction.loop, .cursorDock, .split], id: \.self) { action in
                ShortcutRow(coordinator: coordinator, action: action, mouse: true, systemShortcuts: [], activeRecorderID: $activeRecorderID)
            }
        }
        quickActionsSection
    }

    // MARK: - Unified Interactive Radial Workbench

    private var unifiedRingWorkbenchCard: some View {
        let editorApps = coordinator.ringEditorApps
        let hidesUnlaunched = (coordinator.settings.radialAppContent == .pinnedRunning)
        let runningCount = editorApps.filter { coordinator.isAppRunning($0.bundleIdentifier) }.count

        let previewItems: [LoopRadialRenderItem] = editorApps.map {
            LoopRadialRenderItem(
                id: $0.bundleIdentifier,
                name: $0.displayName,
                icon: coordinator.discovery.icon(for: $0),
                isRunning: coordinator.isAppRunning($0.bundleIdentifier)
            )
        }

        let previewItemIDs = previewItems.map(\.id)
        let safeSel: Int? = previewSelectedIndex.flatMap {
            previewItems.isEmpty ? nil : ($0 < previewItems.count ? $0 : max(0, previewItems.count - 1))
        }
        let focusedPreviewItem = safeSel.flatMap { previewItems[$0] }
        let palette = LoopThemeColors.colors(
            for: coordinator.settings,
            adaptiveIcon: focusedPreviewItem?.icon,
            adaptiveCacheKey: focusedPreviewItem?.id
        )
        let colorAnimKey = coordinator.settings.radialTheme == .adaptiveApp
            ? (focusedPreviewItem?.id ?? "idle")
            : coordinator.settings.radialTheme.rawValue
        let layout = LoopRadialArtwork.previewLayoutMetrics(
            for: coordinator.settings,
            count: max(1, previewItems.count)
        )
        let fitScale = min(0.76, 212.0 / max(1, layout.panelSide))

        let countBadgeText: String = {
            if hidesUnlaunched && !editorApps.isEmpty {
                return "\(runningCount)/\(editorApps.count) \(L10n.t("已启动", "Running"))"
            }
            return "\(editorApps.count) \(L10n.t("个应用", "Apps"))"
        }()

        return TimelineView(.periodic(from: .now, by: 0.45)) { ctx in
            let pStyle = coordinator.settings.effectiveParticleStyle
            let animatePreview = ctx.date < previewBurstUntil || pStyle.isVortexStyle

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [palette.primary.opacity(0.14), palette.secondary.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [palette.primary.opacity(0.70), palette.secondary.opacity(0.55)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: CGFloat(min(4.5, coordinator.settings.previewBorderThickness * 0.65))
                            )
                    )

                LoopRadialArtwork(
                    items: previewItems,
                    selectedIndex: safeSel,
                    wedgeRotationDegrees: previewWedgeDegrees,
                    isShown: previewRingShown,
                    settings: coordinator.settings,
                    isAccessibilityTrusted: coordinator.isAccessibilityTrusted,
                    continuousAnimation: animatePreview,
                    useBehindWindowBlur: false
                )
                .frame(width: layout.panelSide, height: layout.panelSide)
                .scaleEffect(fitScale)
                .frame(height: 224)
                .allowsHitTesting(false)
                .animation(
                    coordinator.settings.ringAnimationSpeed.isInstant
                        ? nil
                        : .spring(response: 0.34, dampingFraction: 0.80),
                    value: previewItemIDs
                )

                if editorApps.isEmpty {
                    Button {
                        showingRingAppPicker = true
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 22))
                            Text(L10n.t("添加圆环应用", "Add Loop Apps"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(palette.primary)
                        .frame(width: 102, height: 102)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.88)))
                        .overlay(
                            Circle().strokeBorder(
                                palette.primary.opacity(0.40),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    ZStack {
                        ForEach(Array(editorApps.enumerated()), id: \.element.bundleIdentifier) { idx, app in
                            let angle = -Double.pi / 2.0 + 2.0 * Double.pi * Double(idx) / Double(max(1, editorApps.count))
                            let isFocused = (safeSel == idx)
                            let r = (layout.orbit + (isFocused ? 5 : 0)) * fitScale
                            let x = CGFloat(cos(angle)) * r
                            let y = CGFloat(sin(angle)) * r
                            let hitSide = max(34, layout.iconSize * fitScale * (isFocused ? 1.24 : 1.0))
                            let isHovered = hoveredRingIconID == app.bundleIdentifier
                            let isDropTargeted = dropTargetRingIconID == app.bundleIdentifier
                            let isHiddenUnlaunched = hidesUnlaunched && !coordinator.isAppRunning(app.bundleIdentifier)

                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        isDropTargeted ? palette.primary : Color.clear,
                                        lineWidth: isDropTargeted ? 2.0 : 0
                                    )
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isDropTargeted ? palette.primary.opacity(0.18) : Color.clear)
                                    )
                                    .frame(width: hitSide, height: hitSide)
                            }
                            .overlay(alignment: .topTrailing) {
                                if isHovered {
                                    Button {
                                        coordinator.setPinState(for: app, inRing: false)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 14))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.black.opacity(0.78))
                                            .shadow(color: .black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 5, y: -5)
                                    .help(L10n.t("移出快捷圆环", "Remove from Loop"))
                                }
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if isHiddenUnlaunched && !isHovered {
                                    Image(systemName: "eye.slash.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(2.5)
                                        .background(Circle().fill(Color.black.opacity(0.60)))
                                        .offset(x: 2, y: 2)
                                }
                            }
                            .contentShape(Rectangle())
                            .help(
                                isHiddenUnlaunched
                                    ? app.displayName + L10n.t(" - 未启动（圆环中已隐藏）", " - Not running (hidden in ring)")
                                    : app.displayName
                            )
                            .onHover { hovering in
                                if hovering {
                                    hoveredRingIconID = app.bundleIdentifier
                                    previewBurstUntil = Date().addingTimeInterval(0.75)
                                    let targetDeg = LoopRadialController.shortestTargetDegrees(
                                        from: previewWedgeDegrees,
                                        toIndex: idx,
                                        count: editorApps.count
                                    )
                                    withAnimation(
                                        coordinator.settings.ringAnimationSpeed.isInstant
                                            ? nil
                                            : .interactiveSpring(response: 0.22, dampingFraction: 0.80)
                                    ) {
                                        previewSelectedIndex = idx
                                        previewWedgeDegrees = targetDeg
                                    }
                                } else if hoveredRingIconID == app.bundleIdentifier {
                                    hoveredRingIconID = nil
                                }
                            }
                            .onTapGesture {
                                previewBurstUntil = Date().addingTimeInterval(0.95)
                                let targetDeg = LoopRadialController.shortestTargetDegrees(
                                    from: previewWedgeDegrees,
                                    toIndex: idx,
                                    count: editorApps.count
                                )
                                withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.80)) {
                                    previewSelectedIndex = idx
                                    previewWedgeDegrees = targetDeg
                                }
                            }
                            .contextMenu {
                                let inIsland = coordinator.isPinnedInIsland(app.bundleIdentifier)
                                Button {
                                    coordinator.setPinState(for: app, inIsland: !inIsland)
                                } label: {
                                    Label(
                                        inIsland ? L10n.t("取消固定", "Unpin") : L10n.t("固定应用", "Pin App"),
                                        systemImage: "dock.rectangle"
                                    )
                                }
                                Button(role: .destructive) {
                                    coordinator.setPinState(for: app, inRing: false)
                                } label: {
                                    Label(L10n.t("移出快捷圆环", "Remove from Loop"), systemImage: "xmark.circle")
                                }
                            }
                            .draggable("ring:\(app.bundleIdentifier)")
                            .dropDestination(for: String.self) { dropped, _ in
                                guard let payload = dropped.first,
                                      payload.hasPrefix("ring:") else { return false }
                                let sourceID = String(payload.dropFirst("ring:".count))
                                guard sourceID != app.bundleIdentifier else { return false }
                                withAnimation(.snappy(duration: 0.22)) {
                                    coordinator.moveRingApp(fromBundleID: sourceID, toBundleID: app.bundleIdentifier)
                                }
                                return true
                            } isTargeted: { targeted in
                                if targeted {
                                    dropTargetRingIconID = app.bundleIdentifier
                                } else if dropTargetRingIconID == app.bundleIdentifier {
                                    dropTargetRingIconID = nil
                                }
                            }
                            .offset(x: x, y: y)
                        }
                    }
                    .frame(height: 224)
                    .animation(
                        coordinator.settings.ringAnimationSpeed.isInstant
                            ? nil
                            : .spring(response: 0.34, dampingFraction: 0.80),
                        value: previewItemIDs
                    )
                }

                VStack {
                    HStack {
                        Text(countBadgeText)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(.ultraThinMaterial))

                        Spacer()

                        HStack(spacing: 6) {
                            Button {
                                showingRingAppPicker = true
                            } label: {
                                Label(L10n.t("添加应用", "Add Apps"), systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.primary)
                            .controlSize(.small)

                            Button {
                                replayPreviewAppearAnimation(for: coordinator.settings.appearAnimationStyle)
                            } label: {
                                Label(L10n.t("重播", "Replay"), systemImage: "arrow.counterclockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)

                    Spacer()

                    HStack {
                        Text(L10n.t("拖拽调序 / 悬停移出", "Drag to reorder / Hover to remove"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 4) {
                            Circle().fill(palette.primary).frame(width: 8, height: 8)
                            Circle().fill(palette.secondary).frame(width: 8, height: 8)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
            }
            .animation(
                coordinator.settings.ringAnimationSpeed.isInstant ? nil : .easeInOut(duration: 0.18),
                value: colorAnimKey
            )
        }
        .frame(height: 264)
        .sheet(isPresented: $showingRingAppPicker) {
            InstalledAppPickerSheet(coordinator: coordinator, target: .ring) {
                openApplicationsPanel(coordinator: coordinator, pinInIsland: false, pinInRing: true)
            }
        }
        .onChange(of: previewItemIDs) { _, newIDs in
            guard !newIDs.isEmpty else {
                previewSelectedIndex = nil
                return
            }
            let targetIdx = min(previewSelectedIndex ?? 0, newIDs.count - 1)
            let targetDeg = LoopRadialController.shortestTargetDegrees(
                from: previewWedgeDegrees,
                toIndex: targetIdx,
                count: newIDs.count
            )
            withAnimation(
                coordinator.settings.ringAnimationSpeed.isInstant
                    ? nil
                    : .interactiveSpring(response: 0.24, dampingFraction: 0.8)
            ) {
                previewSelectedIndex = targetIdx
                previewWedgeDegrees = targetDeg
            }
        }
    }

    private func replayPreviewAppearAnimation(for style: AppearAnimationStyle) {
        previewReplayWork?.cancel()
        previewReplayWork = nil

        let speed = coordinator.settings.ringAnimationSpeed
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let effectiveStyle = reduceMotion ? AppearAnimationStyle.flash : style
        let closeDur = LoopAppearAnimationTiming.closeDuration(
            for: effectiveStyle,
            speed: speed,
            didCommit: false,
            reduceMotion: reduceMotion
        )
        let closeAnim = LoopAppearAnimationTiming.closeAnimation(for: effectiveStyle, duration: max(0.06, closeDur))

        if speed.isInstant || effectiveStyle == .flash {
            previewRingShown = false
            let work = DispatchWorkItem {
                previewRingShown = true
                previewBurstUntil = Date().addingTimeInterval(1.15)
            }
            previewReplayWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
            return
        }

        withAnimation(closeAnim) {
            previewRingShown = false
        }

        let work = DispatchWorkItem {
            let openAnim = LoopAppearAnimationTiming.openAnimation(for: effectiveStyle, speed: speed)
            withAnimation(openAnim) {
                previewRingShown = true
            }
            previewBurstUntil = Date().addingTimeInterval(1.15)
        }
        previewReplayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.10, closeDur + 0.10), execute: work)
    }
}

// MARK: - Interactive Shortcut & Mouse Recorders

private func recorderPortableModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
    var mask: UInt32 = 0
    if flags.contains(.control) { mask |= CustomKeyCombo.modControl }
    if flags.contains(.option) { mask |= CustomKeyCombo.modOption }
    if flags.contains(.shift) { mask |= CustomKeyCombo.modShift }
    if flags.contains(.command) { mask |= CustomKeyCombo.modCommand }
    return mask
}

private extension ShortcutAction {
    var icon: String {
        switch self {
        case .loop: return "circle.circle"
        case .cursorDock: return "cursorarrow.rays"
        case .split: return "rectangle.split.2x1"
        case .edgeDock: return "dock.rectangle"
        case .moveScreen: return "display.2"
        case .numbers: return "number"
        case .quickQuit: return "power"
        }
    }
}

private struct ShortcutRow: View {
    @ObservedObject var coordinator: StageCoordinator
    let action: ShortcutAction
    let mouse: Bool
    let systemShortcuts: Set<CustomKeyCombo>
    @Binding var activeRecorderID: String?
    @State private var monitor: Any?
    @State private var error: String?

    private var settings: StageSettings { coordinator.settings }
    private var id: String { (mouse ? "mouse-" : "key-") + action.rawValue }
    private var recording: Bool { activeRecorderID == id }
    private var keyboard: ShortcutBinding { settings.binding(for: action) }
    private var button: MouseShortcut { settings.mouseBinding(for: action) }
    private var unset: Bool { mouse ? button == .off : keyboard == .off }

    private var label: String {
        if recording {
            if mouse { return L10n.t("请按鼠标键…", "Press a button…") }
            if action == .quickQuit { return L10n.t("按一个字母", "Press a letter") }
            if action == .numbers { return L10n.t("修饰键 + 数字", "Modifier + 1–9") }
            return L10n.t("请按快捷键…", "Press shortcut…")
        }
        if !mouse { return keyboard.label }
        if action == .split && button == .off && settings.radialTrigger != .disabled {
            return L10n.t("环内左键", "Left-click in Loop")
        }
        if button == .chord && settings.radialTrigger == .middleClickDrag {
            return L10n.t("中键 + 右键", "Middle + Right")
        }
        return button.label
    }

    private var warning: String? {
        if let error { return error }
        if !mouse, let system = systemConflict(keyboard) { return system }
        if !mouse, let key = keyboard.combinations.first(where: coordinator.unavailableShortcuts.contains) {
            return L10n.t("\(key.displayString) 注册失败，请换一组按键。", "Couldn’t register \(key.displayString). Try another shortcut.")
        }
        let other = mouse ? settings.mouseConflict(for: action, binding: button)
                          : settings.conflict(for: action, binding: keyboard)
        return other.map { conflictMessage($0) }
    }

    private func systemConflict(_ binding: ShortcutBinding) -> String? {
        guard action != .quickQuit, let key = binding.combinations.first(where: systemShortcuts.contains) else { return nil }
        return L10n.t("macOS 已使用 \(key.displayString)，请换一组按键。", "macOS uses \(key.displayString). Choose another shortcut.")
    }

    private func conflictMessage(_ other: ShortcutAction) -> String {
        L10n.t("与「\(other.title)」冲突，请换一组按键。", "Already used by \(other.title). Choose another shortcut.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: action.icon)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(action.title)
                Spacer(minLength: 4)
                if action == .cursorDock && !settings.cursorIslandEnabled {
                    Button(L10n.t("开启光标 Dock", "Enable Cursor Dock")) {
                        coordinator.updateSettings { $0.cursorIslandEnabled = true }
                    }
                } else {
                    Button {
                        if recording { stopRecording() } else { startRecording() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(label)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .frame(maxWidth: .infinity)
                            Image(systemName: recording ? "xmark" : "pencil")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(recording ? Color.accentColor : .secondary)
                        }
                        .foregroundStyle(recording ? Color.accentColor : (unset ? .secondary : .primary))
                        .padding(.horizontal, 9)
                        .frame(width: 144, height: 25)
                        .background((recording ? Color.accentColor : .secondary).opacity(recording ? 0.12 : 0.08),
                                    in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(recording ? Color.accentColor : .secondary.opacity(0.22), lineWidth: recording ? 1.2 : 0.6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(recording ? L10n.t("按 Esc 取消", "Esc to cancel") : L10n.t("录制新按键", "Record new shortcut"))
                    .accessibilityLabel(Text("\(action.title) · \(label)"))
                    Menu {
                        if mouse { mouseOptions } else { keyboardOptions }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(recording)
                    .accessibilityLabel(Text(L10n.t("\(action.title)选项", "\(action.title) options")))
                }
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, -2)
        .onChange(of: activeRecorderID) { _, next in
            if next != id { removeMonitor() }
            if next != nil && next != id { error = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { stopRecording() }
        }
        .onDisappear { stopRecording() }
    }

    @ViewBuilder
    private var keyboardOptions: some View {
        if action == .loop || action == .split {
            Menu(L10n.t("长按修饰键", "Hold Modifier")) {
                ForEach(RadialModifierKey.allCases) { key in
                    Button(key.label) { save(.hold(key)) }
                }
            }
            Button("⌥ Tab") { save(.key(.optionTab)) }
            Divider()
        }
        let original = StageSettings().binding(for: action)
        Button(L10n.t("恢复默认（\(original.label)）", "Reset to Default (\(original.label))")) { save(original) }
        if !unset {
            Button(L10n.t("停用快捷键", "Disable Shortcut")) { save(.off) }
        }
    }

    @ViewBuilder
    private var mouseOptions: some View {
        if action == .loop {
            Button(MouseShortcut.middle.label) { saveMouse(.middle) }
        } else if settings.supportsMouseChord {
            Button(MouseShortcut.chord.label) { saveMouse(.chord) }
        }
        Button(MouseShortcut.optionMiddle.label) { saveMouse(.optionMiddle) }
        Button(MouseShortcut.optionRight.label) { saveMouse(.optionRight) }
        Divider()
        Button(L10n.t("恢复默认", "Reset to Default")) {
            saveMouse(StageSettings().mouseBinding(for: action))
        }
        Button(action == .split ? L10n.t("仅用环内左键", "Left-click in Loop Only") : L10n.t("停用鼠标按键", "Disable Mouse Button")) {
            saveMouse(.off)
        }
    }

    private func save(_ binding: ShortcutBinding) {
        error = nil
        if let other = settings.conflict(for: action, binding: binding) {
            error = conflictMessage(other)
            return
        }
        if let system = systemConflict(binding) {
            error = system
            return
        }
        let previous = settings
        coordinator.updateSettings { $0.setBinding(binding, for: action) }
        coordinator.setHotkeysSuspended(false)
        if let key = binding.combinations.first(where: coordinator.unavailableShortcuts.contains) {
            coordinator.updateSettings { $0 = previous }
            error = L10n.t("\(key.displayString) 无法注册，已保留原设置。", "Couldn’t register \(key.displayString). Previous shortcut kept.")
        }
    }

    private func saveMouse(_ binding: MouseShortcut) {
        error = nil
        if let other = settings.mouseConflict(for: action, binding: binding) {
            error = conflictMessage(other)
            return
        }
        if binding == .chord && !settings.supportsMouseChord {
            error = L10n.t("请先为快捷圆环设置中键或侧键。", "Set Loop to the middle or a side button first.")
            return
        }
        coordinator.updateSettings { $0.setMouseBinding(binding, for: action) }
    }

    private func startRecording() {
        removeMonitor()
        error = nil
        activeRecorderID = id
        let mask: NSEvent.EventTypeMask = mouse ? [.otherMouseDown, .rightMouseDown, .keyDown] : .keyDown
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            let mods = recorderPortableModifiers(from: event.modifierFlags)
            if event.type == .keyDown && event.keyCode == 53 {
                error = nil
                stopRecording()
                return nil
            }
            if mouse {
                guard event.type != .keyDown else { return event }
                guard event.buttonNumber != 1 || mods != 0 else {
                    error = L10n.t("右键请搭配修饰键，保留系统菜单。", "Use a modifier with right-click to keep context menus.")
                    return nil
                }
                saveMouse(.button(event.buttonNumber, mods))
            } else {
                let combo = CustomKeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
                if action == .quickQuit {
                    var candidate = settings
                    guard candidate.setBinding(.key(combo), for: action) else {
                        error = L10n.t("请单独按一个字母键。", "Press a single letter without modifiers.")
                        return nil
                    }
                    save(.key(combo))
                    stopRecording()
                    return nil
                }
                guard combo.isValidShortcut, mods != CustomKeyCombo.modShift || CustomKeyCombo.isFunctionKey(combo.keyCode) else {
                    error = L10n.t("请搭配 ⌘、⌥ 或 ⌃，也可以用功能键。", "Use ⌘, ⌥, ⌃ or a function key.")
                    return nil
                }
                if action == .numbers {
                    guard CustomKeyCombo.numberKeyCodes.contains(combo.keyCode) else {
                        error = L10n.t("按住修饰键，再按 1–9 中的任意数字。", "Hold a modifier and press a number from 1 to 9.")
                        return nil
                    }
                    save(.numbers(mods))
                } else {
                    save(.key(combo))
                }
            }
            stopRecording()
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func stopRecording() {
        removeMonitor()
        if recording { activeRecorderID = nil }
    }
}

// MARK: - macOS 26 Style Dynamic Island Appearance & Liquid Glass Controls

private struct IslandThemeCardRow: View {
    let selectedTheme: DynamicIslandTheme
    let onSelect: (DynamicIslandTheme) -> Void

    private let options: [DynamicIslandTheme] = [.appleGlass, .obsidian]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(L10n.t("外观", "Appearance"))
                .padding(.top, 4)

            Spacer()

            HStack(spacing: 14) {
                ForEach(options) { theme in
                    let isSelected = (theme == selectedTheme)
                    Button {
                        onSelect(theme)
                    } label: {
                        VStack(spacing: 5) {
                            themeThumbnail(for: theme)
                                .frame(width: 78, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? Color.accentColor : Color.primary.opacity(0.16),
                                            lineWidth: isSelected ? 2.4 : 0.9
                                        )
                                )
                                .shadow(
                                    color: isSelected ? Color.accentColor.opacity(0.24) : Color.black.opacity(0.08),
                                    radius: isSelected ? 4 : 2,
                                    y: 1
                                )

                            Text(theme.label)
                                .font(.caption)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func themeThumbnail(for theme: DynamicIslandTheme) -> some View {
        ZStack(alignment: .top) {
            // Vivid desktop wallpaper backdrop
            LinearGradient(
                colors: theme == .obsidian
                    ? [Color(red: 0.10, green: 0.18, blue: 0.42), Color(red: 0.06, green: 0.09, blue: 0.24)]
                    : [Color(red: 0.24, green: 0.62, blue: 0.96), Color(red: 0.16, green: 0.44, blue: 0.86)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Sunlit cloud highlight
            Circle()
                .fill(Color.white.opacity(theme == .obsidian ? 0.14 : 0.36))
                .frame(width: 44, height: 44)
                .blur(radius: 10)
                .offset(x: 18, y: 12)

            // Miniature desktop window corner (like System Settings -> Appearance)
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(theme == .obsidian ? Color(white: 0.13) : Color.white.opacity(0.92))
                        .frame(width: 48, height: 22)
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 3) {
                                Circle().fill(Color(red: 1.0, green: 0.38, blue: 0.35)).frame(width: 4, height: 4)
                                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 4, height: 4)
                                Circle().fill(Color(red: 0.16, green: 0.80, blue: 0.32)).frame(width: 4, height: 4)
                            }
                            .padding(.top, 5)
                            .padding(.leading, 5)
                        }
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        .offset(x: 6, y: 4)
                }
            }

            // Miniature top-anchored Dynamic Island pill
            if theme == .appleGlass {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 6,
                    bottomTrailingRadius: 6,
                    topTrailingRadius: 0
                )
                .fill(.ultraThinMaterial)
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 6,
                        bottomTrailingRadius: 6,
                        topTrailingRadius: 0
                    )
                    .fill(Color.white.opacity(0.18))
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 6,
                        bottomTrailingRadius: 6,
                        topTrailingRadius: 0
                    )
                    .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.7)
                )
                .frame(width: 44, height: 13)
            } else {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 6,
                    bottomTrailingRadius: 6,
                    topTrailingRadius: 0
                )
                .fill(Color.black.opacity(0.94))
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 6,
                        bottomTrailingRadius: 6,
                        topTrailingRadius: 0
                    )
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
                )
                .frame(width: 44, height: 13)
            }
        }
    }
}

private struct LiquidGlassClarityRow: View {
    @ObservedObject var coordinator: StageCoordinator

    private var frostValue: Double {
        coordinator.settings.clampedGlassOpacity
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Liquid Glass")
                Text(L10n.t("透明度 \(Int(round((1.0 - frostValue) * 100)))%", "Clarity \(Int(round((1.0 - frostValue) * 100)))%"))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)

            Spacer()

            VStack(spacing: 8) {
                liquidGlassPreviewCard

                HStack(spacing: 10) {
                    Button {
                        coordinator.updateSettings {
                            $0.glassOpacity = 0.0
                            $0.glassStyle = .clear
                        }
                    } label: {
                        Image(systemName: "square.on.square")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(frostValue <= 0.15 ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("清透（类似系统 Dock）", "Clear (Like macOS Dock)"))

                    Slider(
                        value: Binding(
                            get: { coordinator.settings.clampedGlassOpacity },
                            set: { val in
                                let clamped = min(1.0, max(0.0, (val * 100).rounded() / 100))
                                coordinator.updateSettings {
                                    $0.glassOpacity = clamped
                                    $0.glassStyle = StageSettings.derivedGlassStyle(forOpacity: clamped)
                                }
                            }
                        ),
                        in: 0.0...1.0,
                        step: 0.01
                    )
                    .labelsHidden()

                    Button {
                        coordinator.updateSettings {
                            $0.glassOpacity = 1.0
                            $0.glassStyle = .frosted
                        }
                    } label: {
                        Image(systemName: "square.2.layers.3d.top.filled")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(frostValue >= 0.85 ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("柔和磨砂", "Frosted / Tinted"))
                }

                HStack {
                    Text(L10n.t("清透", "Clear"))
                    Spacer()
                    Text(L10n.t("磨砂", "Tinted"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22)
            }
            .frame(maxWidth: 320)
        }
        .padding(.vertical, 4)
    }

    private func previewRimAngularGradient(peak: Double, mid: Double) -> AngularGradient {
        AngularGradient(
            gradient: Gradient(stops: [
                .init(color: Color.white.opacity(mid), location: 0.00),
                .init(color: Color.white.opacity(peak * 0.92), location: 0.125),
                .init(color: Color.white.opacity(mid), location: 0.25),
                .init(color: Color.white.opacity(peak * 0.72), location: 0.375),
                .init(color: Color.white.opacity(mid * 1.1), location: 0.50),
                .init(color: Color.white.opacity(peak), location: 0.625),
                .init(color: Color.white.opacity(mid), location: 0.75),
                .init(color: Color.white.opacity(peak * 0.78), location: 0.875),
                .init(color: Color.white.opacity(mid), location: 1.00)
            ]),
            center: .center
        )
    }

    private var liquidGlassPreviewCard: some View {
        let layers = StageSettings.glassLayerOpacities(forFrost: frostValue)
        let rim = StageSettings.glassRimMetrics(forFrost: frostValue, isDark: false)
        let bodySheenColors: [Color] = [
            Color.white.opacity(0.14 + layers.tintVeil * 0.48),
            Color.white.opacity(0.05 + layers.tintVeil * 0.28),
            Color.white.opacity(0.11 + layers.tintVeil * 0.36)
        ]
        let demoIcons: [(Color, String)] = [
            (Color(red: 0.18, green: 0.54, blue: 0.96), "safari.fill"),
            (Color(red: 0.24, green: 0.76, blue: 0.42), "message.fill"),
            (Color(red: 0.94, green: 0.44, blue: 0.24), "sparkles"),
            (Color(red: 0.56, green: 0.38, blue: 0.92), "terminal.fill")
        ]

        return ZStack(alignment: .top) {
            // Vivid daytime sky + sharp architectural shapes directly behind the island so sharp vs blurred is obvious
            LinearGradient(
                colors: [
                    Color(red: 0.14, green: 0.48, blue: 0.86),
                    Color(red: 0.34, green: 0.68, blue: 0.94),
                    Color(red: 0.24, green: 0.58, blue: 0.44)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Crisp architectural ring & window edge behind the pill
            HStack(spacing: 12) {
                Circle()
                    .strokeBorder(Color(red: 0.98, green: 0.84, blue: 0.44).opacity(0.85), lineWidth: 5)
                    .frame(width: 44, height: 44)
                    .offset(x: -18, y: -6)

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.82))
                    .frame(width: 72, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(red: 0.14, green: 0.46, blue: 0.88).opacity(0.32))
                            .padding(5)
                    )
                    .rotationEffect(.degrees(-10))
                    .offset(x: 16, y: -2)
            }

            // Bottom subtle banner reminiscent of Apple Park card
            VStack {
                Spacer()
                HStack {
                    Text(L10n.t("边缘 Dock", "Edge Dock"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.82))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial)
            }

            // Live Liquid Glass Dynamic Island pill reacting to slider
            HStack(spacing: 8) {
                ForEach(0..<demoIcons.count, id: \.self) { idx in
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(demoIcons[idx].0)
                            .frame(width: 22, height: 22)
                        Image(systemName: demoIcons[idx].1)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background {
                let pillShape = UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 12,
                    bottomTrailingRadius: 12,
                    topTrailingRadius: 0
                )
                ZStack {
                    if #available(macOS 26.0, *) {
                        if layers.clearBlur > 0.005 {
                            Color.clear
                                .glassEffect(.clear, in: pillShape)
                                .opacity(layers.clearBlur)
                        }
                        if layers.regularBlur > 0.005 {
                            Color.clear
                                .glassEffect(.regular, in: pillShape)
                                .opacity(layers.regularBlur)
                        }
                    } else if layers.clearBlur > 0.005 {
                        pillShape.fill(.ultraThinMaterial)
                            .opacity(layers.clearBlur * 0.65 + layers.regularBlur * 0.35)
                    }
                    pillShape.fill(
                        LinearGradient(
                            colors: bodySheenColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    pillShape.inset(by: 1.2).stroke(
                        previewRimAngularGradient(peak: rim.bevelPeakAlpha, mid: rim.bevelMidAlpha),
                        lineWidth: rim.bevelWidth
                    )
                    .blur(radius: rim.bevelBlur)
                    .clipShape(pillShape)
                    pillShape.inset(by: 0.7).stroke(
                        previewRimAngularGradient(peak: rim.specularPeakAlpha, mid: rim.specularMidAlpha),
                        lineWidth: 1.0
                    )
                    .clipShape(pillShape)
                    pillShape.strokeBorder(Color.black.opacity(rim.outerContactAlpha), lineWidth: 0.55)
                }
            }
        }
        .frame(height: 82)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        )
    }
}

private enum EdgeIslandSegment: String, CaseIterable, Identifiable {
    case off
    case unlaunched
    case running
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return L10n.t("关闭", "Off")
        case .unlaunched: return L10n.t("未启动", "Stopped")
        case .running: return L10n.t("运行中", "Running")
        case .all: return L10n.t("全部", "All")
        }
    }
}

    private enum CursorIslandSegment: String, CaseIterable, Identifiable {
    case off
    case running
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return L10n.t("关闭", "Off")
        case .running: return L10n.t("运行中", "Running")
        case .all: return L10n.t("全部", "All")
        }
    }
}

private extension SettingsView {
    @ViewBuilder
    var excludedAppsSection: some View {
        Section(L10n.t("在指定应用中停用", "Disable in Specific Apps")) {
            Text(L10n.t(
                "使用以下应用时暂停 iRing。",
                "Pause iRing while using these apps."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            if coordinator.settings.excludedAppBundleIDs.isEmpty {
                HStack {
                    Text(L10n.t("未设置", "None"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    addExcludedAppMenu
                }
            } else {
                ForEach(coordinator.settings.excludedAppBundleIDs, id: \.self) { bid in
                    let resolved = resolveExcludedAppDisplay(bundleID: bid)
                    HStack(spacing: 10) {
                        if let icon = resolved.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        } else {
                            Image(systemName: "app.dashed")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(resolved.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            if resolved.name != bid {
                                Text(bid)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        Button {
                            coordinator.setAppExcluded(false, bundleID: bid)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("移除", "Remove"))
                    }
                }

                HStack {
                    Spacer()
                    addExcludedAppMenu
                }
            }
        }
    }

    var addExcludedAppMenu: some View {
        let runningCandidates = coordinator.runningRegularApps.filter {
            !coordinator.isAppExcluded($0.bundleIdentifier)
        }
        let recommendedCandidates = StageSettings.recommendedExcludedApps.filter {
            !coordinator.isAppExcluded($0.bundleID)
        }

        return Menu {
            if !runningCandidates.isEmpty {
                Section(L10n.t("正在运行", "Running")) {
                    ForEach(runningCandidates, id: \.bundleIdentifier) { app in
                        Button(app.displayName) {
                            coordinator.setAppExcluded(true, bundleID: app.bundleIdentifier)
                        }
                    }
                }
            }

            if !recommendedCandidates.isEmpty {
                Section(L10n.t("常见画布与远程应用", "Design, 3D & Remote")) {
                    ForEach(recommendedCandidates, id: \.bundleID) { rec in
                        Button(rec.displayName) {
                            coordinator.setAppExcluded(true, bundleID: rec.bundleID)
                        }
                    }
                }
            }

            Divider()

            Button(L10n.t("选择其他应用…", "Choose App…")) {
                pickExcludedApplicationFromDisk()
            }
        } label: {
            Label(L10n.t("添加应用", "Add App"), systemImage: "plus")
        }
        .controlSize(.small)
    }

    func resolveExcludedAppDisplay(bundleID: String) -> (name: String, icon: NSImage?) {
        if let known = coordinator.apps.first(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame })
            ?? coordinator.runningRegularApps.first(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return (known.displayName, coordinator.discovery.icon(for: known))
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let item = coordinator.discovery.appItem(from: appURL) {
            return (item.displayName, coordinator.discovery.icon(for: item))
        }
        if let rec = StageSettings.recommendedExcludedApps.first(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return (rec.displayName, nil)
        }
        return (bundleID, nil)
    }

    func pickExcludedApplicationFromDisk() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.t("添加", "Add")
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let bid = Bundle(url: url)?.bundleIdentifier {
                    coordinator.setAppExcluded(true, bundleID: bid)
                }
            }
        }
    }

    var quickActionsSection: some View {
        Section {
            HStack {
                Label(L10n.t("指向应用图标", "Point to an app"), systemImage: "cursorarrow")
                Spacer()
                Text(L10n.t("滚动或双指滑动切换窗口", "Scroll or swipe to switch windows"))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    var statusAndDiagnosticsSection: some View {
        let healthy = coordinator.isRuntimeHealthy
        let statusColor: Color = healthy
            ? iRingDesignTokens.successGreen(dark: true)
            : iRingDesignTokens.warnOrange(dark: true)
        let statusTitle: String = {
            if healthy {
                return L10n.t("运行正常", "Running Normally")
            }
            if !coordinator.isAccessibilityTrusted {
                return L10n.t("辅助功能未授权", "Accessibility Required")
            }
            return L10n.t("系统权限需刷新，建议重启生效", "Permission needs refresh — relaunch recommended")
        }()

        Section(L10n.t("版本与运行状态", "Version & Status")) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if !coordinator.isAccessibilityTrusted {
                    Button(L10n.t("打开系统设置", "Open System Settings")) {
                        coordinator.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if !healthy {
                    Button(L10n.t("重启 iRing", "Relaunch iRing")) {
                        coordinator.relaunchSelf()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .onAppear {
                coordinator.refreshSecureEventInputStatus()
            }

            if healthy && coordinator.isSecureEventInputActive {
                HStack(spacing: 10) {
                    Circle()
                        .fill(iRingDesignTokens.warnOrange(dark: true))
                        .frame(width: 8, height: 8)
                    Text(L10n.t(
                        "输入密码时长按快捷键暂停，离开密码框后恢复。",
                        "Hold shortcuts resume when you leave the password field."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("刷新", "Refresh")) {
                        coordinator.refreshSecureEventInputStatus()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("当前版本 v\(coordinator.currentAppVersionString)", "Version v\(coordinator.currentAppVersionString)"))
                        .monospacedDigit()
                    switch coordinator.updateCheckStatus {
                    case .updateAvailable(let rel):
                        Text(L10n.t("发现新版本 v\(rel.displayVersion)", "New version v\(rel.displayVersion) available"))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Color.accentColor)
                    case .upToDate:
                        Text(L10n.t("已是最新版本", "Up to date"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .failed:
                        Text(L10n.t("检查失败，请稍后重试", "Check failed, try again later"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .checking:
                        Text(L10n.t("正在检查更新…", "Checking for updates…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .idle:
                        EmptyView()
                    }
                }
                Spacer()
                if coordinator.availableUpdate != nil {
                    Button(L10n.t("下载更新", "Download")) {
                        coordinator.openAvailableUpdateDownload()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button(L10n.t("检查更新", "Check")) {
                    coordinator.checkForUpdates(manual: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(coordinator.isCheckingForUpdates)
            }

            Toggle(L10n.t("启动时自动检查更新", "Check for Updates on Launch"), isOn: Binding(
                get: { coordinator.settings.autoCheckForUpdates },
                set: { val in coordinator.updateSettings { $0.autoCheckForUpdates = val } }
            ))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("本地诊断信息", "Local Diagnostics"))
                    Text(L10n.t(
                        "仅含版本、屏幕布局与最近异常，不联网、不含隐私内容",
                        "Version, display layout & recent events only; offline & privacy-safe"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.t("复制诊断信息", "Copy Diagnostics")) {
                    let report = coordinator.buildDiagnosticReportText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    FloatingCalloutToastController.shared.show(
                        icon: "doc.on.clipboard.fill",
                        text: L10n.t("已复制诊断信息", "Diagnostics Copied"),
                        appearanceMode: coordinator.settings.appearanceMode,
                        theme: coordinator.settings.dynamicIslandTheme,
                        glassOpacity: coordinator.settings.clampedGlassOpacity
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}
