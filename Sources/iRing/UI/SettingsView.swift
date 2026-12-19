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
        case .controls: return L10n.t("操控", "Controls")
        case .dynamicIsland: return L10n.t("浮岛", "Islands")
        case .radialRing: return L10n.t("圆环", "Loop Ring")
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

private enum AppRingKeyboardChoice: String, CaseIterable, Identifiable {
    case holdModifier
    case optionTab
    case keyCombo
    case disabled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .holdModifier: return L10n.t("长按修饰键", "Hold Modifier")
        case .optionTab: return "⌥ Tab"
        case .keyCombo: return L10n.t("自定义快捷键", "Custom Shortcut")
        case .disabled: return L10n.t("关闭", "Off")
        }
    }
}

private enum SplitMouseChoice: String, CaseIterable, Identifiable {
    case inRingLeftClick
    case middleRightChord
    case optionMiddle
    case optionRight
    case customMouse

    var id: String { rawValue }

    func label(for radialTrigger: RadialTriggerMode) -> String {
        switch self {
        case .inRingLeftClick: return L10n.t("环内左键", "Left-Click in Ring")
        case .middleRightChord:
            return radialTrigger == .customMouse
                ? L10n.t("环内右键", "Right-Click in Ring")
                : L10n.t("中键 + 右键", "Mid + Right")
        case .optionMiddle: return L10n.t("⌥ + 中键", "⌥ + Middle")
        case .optionRight: return L10n.t("⌥ + 右键", "⌥ + Right")
        case .customMouse: return L10n.t("自定义按键", "Custom Button")
        }
    }
}

private enum SplitKeyboardChoice: String, CaseIterable, Identifiable {
    case optionTab
    case holdModifier
    case keyCombo
    case inRingTap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .optionTab: return "⌥ Tab"
        case .holdModifier: return L10n.t("长按修饰键", "Hold Modifier")
        case .keyCombo: return L10n.t("自定义快捷键", "Custom Shortcut")
        case .inRingTap: return L10n.t("环内轻点", "Tap in Ring")
        }
    }
}

private enum CursorIslandMouseChoice: String, CaseIterable, Identifiable {
    case middleRightChord
    case optionMiddle
    case optionRight
    case customMouse
    case none

    var id: String { rawValue }

    func label(for radialTrigger: RadialTriggerMode) -> String {
        switch self {
        case .middleRightChord:
            return radialTrigger == .customMouse
                ? L10n.t("环内右键", "Right-Click in Ring")
                : L10n.t("中键 + 右键", "Mid + Right")
        case .optionMiddle: return L10n.t("⌥ + 中键", "⌥ + Middle")
        case .optionRight: return L10n.t("⌥ + 右键", "⌥ + Right")
        case .customMouse: return L10n.t("自定义按键", "Custom Button")
        case .none: return L10n.t("关闭", "Off")
        }
    }
}

/// Focused macOS native Settings window organized into 4 orthogonal progressive tabs.
public struct SettingsView: View {
    @ObservedObject var coordinator: StageCoordinator
    @State private var selectedTab: SettingsTab = .controls
    @State private var activeRecorderID: String? = nil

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
                    "用于切换窗口、分屏落点与同步未读红点。",
                    "Required to switch windows, tile splits, and sync unread badges."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.t("前往授权", "Authorize")) {
                coordinator.requestAccessibilityPermission()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(L10n.t("重启生效", "Relaunch")) {
                coordinator.relaunchSelf()
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func animationSpeedSlider(title: String, selection: Binding<AnimationSpeedPreset>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(selection.wrappedValue.shortLabel)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.16)))
            }
            Slider(
                value: Binding(
                    get: { selection.wrappedValue.sliderIndex },
                    set: { val in
                        selection.wrappedValue = AnimationSpeedPreset.from(sliderIndex: val)
                    }
                ),
                in: 0...3,
                step: 1
            ) {
                EmptyView()
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
            HStack {
                ForEach(AnimationSpeedPreset.allCases) { preset in
                    Text(preset.shortLabel)
                        .font(.caption2)
                        .foregroundStyle(selection.wrappedValue == preset ? .primary : .secondary)
                    if preset != .relaxed {
                        Spacer()
                    }
                }
            }
        }
        .padding(.vertical, 2)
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

        Section(L10n.t("浮岛形态", "Island Mode")) {
            HStack {
                Text(L10n.t("光标岛", "Cursor Island"))
                Spacer()
                Picker(L10n.t("光标岛", "Cursor Island"), selection: cursorIslandSegmentBinding) {
                    ForEach(CursorIslandSegment.allCases) { seg in
                        Text(seg.label).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }

            HStack {
                Text(L10n.t("边缘岛", "Edge Island"))
                Spacer()
                Picker(L10n.t("边缘岛", "Edge Island"), selection: edgeIslandSegmentBinding) {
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
                    Text(L10n.t("浮岛排版", "Floating Layout"))
                    Spacer()
                    Picker(
                        L10n.t("浮岛排版", "Floating Layout"),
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

            Text(
                L10n.t(
                    "默认开启光标岛，边缘岛可随时按需打开。",
                    "Cursor Island is on by default; enable Edge Island anytime."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if showsAppearanceControls {
            Section(L10n.t("浮岛应用", "Island Apps")) {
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

                Toggle(L10n.t("同步系统程序坞", "Sync with macOS Dock"), isOn: Binding(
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

                    Toggle(L10n.t("固定展开", "Keep Island Expanded"), isOn: Binding(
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

                if coordinator.settings.cursorIslandEnabled {
                    Toggle(L10n.t("光标岛音效", "Cursor Island Sound"), isOn: Binding(
                        get: { coordinator.settings.cursorIslandSoundEffects },
                        set: { val in coordinator.updateSettings { $0.cursorIslandSoundEffects = val } }
                    ))
                }
            }
        }
    }

    // MARK: - Tab 3: Loop Radial Ring

    @ViewBuilder
    private var radialRingSections: some View {
        Section(L10n.t("快捷圆环", "Loop Ring")) {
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
                Text(L10n.t("圆环大小", "Ring Diameter"))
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
                Toggle(L10n.t("拖拽贴边分屏", "Drag to Snap Windows"), isOn: Binding(
                    get: { coordinator.settings.windowDragSnapEnabled },
                    set: { val in coordinator.updateSettings { $0.windowDragSnapEnabled = val } }
                ))
                Text(L10n.t(
                    "鼠标移近左右边缘即可吸附，松手自动分屏；回拉、按 Esc 或点右键可取消",
                    "Move cursor near left or right edge and release to snap; pull back, press Esc, or right-click to cancel"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if coordinator.settings.windowDragSnapEnabled {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L10n.t("顶部布局栏", "Top Snap Layout Bar"), isOn: Binding(
                        get: { coordinator.settings.windowDragSnapTopBarEnabled },
                        set: { val in coordinator.updateSettings { $0.windowDragSnapTopBarEnabled = val } }
                    ))
                    Text(L10n.t(
                        "拖到屏幕顶中滑出多布局；全屏后双击顶栏空白处还原",
                        "Drag to top-center for layouts; double-click top bar to exit full screen"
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

            Toggle(L10n.t("开机自启", "Launch at Login"), isOn: Binding(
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
                        "右键边缘岛或重新打开应用可进入设置",
                        "Right-click Edge Island or reopen app for Settings"
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(L10n.t("入门引导", "Walkthrough"))
                Spacer()
                Button(L10n.t("重新观看", "Replay")) {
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

            animationSpeedSlider(
                title: L10n.t("动画速度", "Animation Speed"),
                selection: Binding(
                    get: { coordinator.settings.animationSpeed },
                    set: { val in
                        coordinator.updateSettings { $0.setUnifiedAnimationSpeed(val) }
                    }
                )
            )

            Toggle(L10n.t("触控板震动", "Trackpad Haptics"), isOn: Binding(
                get: { coordinator.settings.radialHapticsEnabled },
                set: { val in coordinator.updateSettings { $0.radialHapticsEnabled = val } }
            ))
        }

        excludedAppsSection

        statusAndDiagnosticsSection
    }

    // MARK: - Tab 1: Controls & Shortcuts

    private func controlSettingRow<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer()
            content()
        }
        .padding(.vertical, 3)
    }

    private var appRingKeyboardChoiceBinding: Binding<AppRingKeyboardChoice> {
        Binding(
            get: {
                let s = coordinator.settings
                if s.optionKeyboardRole == .holdSplitTabApp && s.radialKeyboardMode == .disabled {
                    return .optionTab
                }
                switch s.radialKeyboardMode {
                case .modifierHold: return .holdModifier
                case .keyCombo: return .keyCombo
                case .disabled: return .disabled
                }
            },
            set: { choice in
                coordinator.updateSettings { s in
                    switch choice {
                    case .holdModifier:
                        if s.optionKeyboardRole == .holdSplitTabApp {
                            s.applyOptionKeyboardRole(.holdAppTabSplit)
                        } else {
                            s.radialKeyboardMode = .modifierHold
                        }
                    case .optionTab:
                        s.applyOptionKeyboardRole(.holdSplitTabApp)
                    case .keyCombo:
                        s.radialKeyboardMode = .keyCombo
                    case .disabled:
                        s.radialKeyboardMode = .disabled
                    }
                }
            }
        )
    }

    private func splitMouseChoiceBinding(supportsTwoFingerChord: Bool) -> Binding<SplitMouseChoice> {
        Binding(
            get: {
                let s = coordinator.settings
                switch s.splitMouseTrigger {
                case .optionMiddle: return .optionMiddle
                case .optionRight: return .optionRight
                case .customMouse: return .customMouse
                case .optionScroll, .disabled:
                    if supportsTwoFingerChord && (s.mouseChordAction == .splitRing || !s.cursorIslandEnabled) {
                        return .middleRightChord
                    }
                    return .inRingLeftClick
                }
            },
            set: { choice in
                coordinator.updateSettings { s in
                    switch choice {
                    case .inRingLeftClick:
                        s.splitMouseTrigger = .disabled
                        if s.mouseChordAction == .splitRing && s.cursorIslandEnabled {
                            s.mouseChordAction = .cursorIsland
                        }
                    case .middleRightChord:
                        s.splitMouseTrigger = .disabled
                        s.mouseChordAction = .splitRing
                    case .optionMiddle:
                        s.splitMouseTrigger = .optionMiddle
                        if s.mouseChordAction == .splitRing && s.cursorIslandEnabled {
                            s.mouseChordAction = .cursorIsland
                        }
                    case .optionRight:
                        s.splitMouseTrigger = .optionRight
                        if s.mouseChordAction == .splitRing && s.cursorIslandEnabled {
                            s.mouseChordAction = .cursorIsland
                        }
                    case .customMouse:
                        s.splitMouseTrigger = .customMouse
                        if s.mouseChordAction == .splitRing && s.cursorIslandEnabled {
                            s.mouseChordAction = .cursorIsland
                        }
                    }
                }
            }
        )
    }

    private var splitKeyboardChoiceBinding: Binding<SplitKeyboardChoice> {
        Binding(
            get: {
                let s = coordinator.settings
                switch s.splitKeyboardMode {
                case .modifierHold: return .holdModifier
                case .keyCombo: return .keyCombo
                case .disabled:
                    return s.optionKeyboardRole == .holdAppTabSplit ? .optionTab : .inRingTap
                }
            },
            set: { choice in
                coordinator.updateSettings { s in
                    switch choice {
                    case .optionTab:
                        s.applyOptionKeyboardRole(.holdAppTabSplit)
                    case .holdModifier:
                        if s.optionKeyboardRole == .holdAppTabSplit {
                            s.applyOptionKeyboardRole(.holdSplitTabApp)
                        } else {
                            s.splitKeyboardMode = .modifierHold
                            s.splitRingHotkeyEnabled = false
                        }
                    case .keyCombo:
                        s.splitKeyboardMode = .keyCombo
                        s.splitRingHotkeyEnabled = true
                    case .inRingTap:
                        s.splitKeyboardMode = .disabled
                        s.splitRingHotkeyEnabled = false
                    }
                }
            }
        )
    }

    private func cursorIslandMouseChoiceBinding(supportsTwoFingerChord: Bool) -> Binding<CursorIslandMouseChoice> {
        Binding(
            get: {
                let s = coordinator.settings
                switch s.cursorIslandMouseTrigger {
                case .optionMiddle: return .optionMiddle
                case .optionRight: return .optionRight
                case .customMouse: return .customMouse
                case .optionScroll, .disabled:
                    if supportsTwoFingerChord && s.mouseChordAction == .cursorIsland {
                        return .middleRightChord
                    }
                    return .none
                }
            },
            set: { choice in
                coordinator.updateSettings { s in
                    switch choice {
                    case .middleRightChord:
                        s.cursorIslandMouseTrigger = .disabled
                        s.mouseChordAction = .cursorIsland
                    case .optionMiddle:
                        s.cursorIslandMouseTrigger = .optionMiddle
                        if s.mouseChordAction == .cursorIsland {
                            s.mouseChordAction = .splitRing
                        }
                    case .optionRight:
                        s.cursorIslandMouseTrigger = .optionRight
                        if s.mouseChordAction == .cursorIsland {
                            s.mouseChordAction = .splitRing
                        }
                    case .customMouse:
                        s.cursorIslandMouseTrigger = .customMouse
                        if s.mouseChordAction == .cursorIsland {
                            s.mouseChordAction = .splitRing
                        }
                    case .none:
                        s.cursorIslandMouseTrigger = .disabled
                        if s.mouseChordAction == .cursorIsland {
                            s.mouseChordAction = .splitRing
                        }
                    }
                }
            }
        )
    }

    @ViewBuilder
    private var controlsSections: some View {
        let conflicts = coordinator.settings.modifierKeyConflicts()
        if !conflicts.isEmpty {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("修饰键存在冲突", "Modifier Key Conflict"))
                            .font(.headline)
                        ForEach(Array(conflicts.enumerated()), id: \.offset) { _, conflict in
                            Text(conflict.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(L10n.t("自动修正", "Auto-Fix")) {
                        coordinator.updateSettings { $0.resolveModifierKeyConflicts() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
            }
        }

        let inputMode = coordinator.settings.inputControlMode
        let supportsTwoFingerChord = coordinator.settings.radialTrigger == .middleClickDrag
            || (coordinator.settings.radialTrigger == .customMouse && coordinator.settings.radialCustomMouseButton != 1)

        Section {
            HStack {
                Text(L10n.t("呼出方式", "Triggers"))
                    .fontWeight(.medium)
                Spacer()
                Picker("", selection: Binding(
                    get: { coordinator.settings.inputControlMode },
                    set: { mode in
                        coordinator.updateSettings { $0.applyInputControlMode(mode) }
                    }
                )) {
                    ForEach(InputControlMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 160)
            }

            if inputMode == .mouse {
                // 1. Loop Ring (Mouse)
                controlSettingRow(L10n.t("快捷圆环", "Loop Ring")) {
                    HStack(spacing: 8) {
                        Picker(L10n.t("快捷圆环", "Loop Ring"), selection: Binding(
                            get: { coordinator.settings.radialTrigger },
                            set: { val in coordinator.updateSettings { $0.radialTrigger = val } }
                        )) {
                            ForEach(RadialTriggerMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()

                        if coordinator.settings.radialTrigger == .customMouse {
                            MouseButtonRecorderPill(
                                recorderID: "mouseAppRing",
                                activeRecorderID: $activeRecorderID,
                                displayString: coordinator.settings.customMouseTriggerDisplayString
                            ) { btn, mods in
                                coordinator.updateSettings {
                                    $0.radialTrigger = .customMouse
                                    $0.radialCustomMouseButton = btn
                                    $0.radialCustomMouseModifiers = mods
                                }
                            }
                        }
                    }
                }

                // 2. Split Ring (Mouse)
                let splitChoices: [SplitMouseChoice] = supportsTwoFingerChord
                    ? [.inRingLeftClick, .middleRightChord, .optionMiddle, .optionRight, .customMouse]
                    : [.inRingLeftClick, .optionMiddle, .optionRight, .customMouse]

                controlSettingRow(L10n.t("分屏环", "Split Ring")) {
                    HStack(spacing: 8) {
                        Picker(L10n.t("分屏环", "Split Ring"), selection: splitMouseChoiceBinding(supportsTwoFingerChord: supportsTwoFingerChord)) {
                            ForEach(splitChoices) { choice in
                                Text(choice.label(for: coordinator.settings.radialTrigger)).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()

                        if coordinator.settings.splitMouseTrigger == .customMouse {
                            MouseButtonRecorderPill(
                                recorderID: "mouseSplitRing",
                                activeRecorderID: $activeRecorderID,
                                displayString: coordinator.settings.splitCustomMouseDisplayString
                            ) { btn, mods in
                                coordinator.updateSettings {
                                    $0.splitMouseTrigger = .customMouse
                                    $0.splitCustomMouseButton = btn
                                    $0.splitCustomMouseModifiers = mods
                                }
                            }
                        }
                    }
                }

                // 3. Cursor Island (Mouse)
                if !coordinator.settings.cursorIslandEnabled {
                    controlSettingRow(L10n.t("光标岛", "Cursor Island")) {
                        Button(L10n.t("开启", "Enable")) {
                            coordinator.updateSettings { $0.cursorIslandEnabled = true }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                } else {
                    let cursorChoices: [CursorIslandMouseChoice] = supportsTwoFingerChord
                        ? [.middleRightChord, .optionMiddle, .optionRight, .customMouse, .none]
                        : [.optionMiddle, .optionRight, .customMouse, .none]

                    controlSettingRow(L10n.t("光标岛", "Cursor Island")) {
                        HStack(spacing: 8) {
                            Picker(L10n.t("光标岛", "Cursor Island"), selection: cursorIslandMouseChoiceBinding(supportsTwoFingerChord: supportsTwoFingerChord)) {
                                ForEach(cursorChoices) { choice in
                                    Text(choice.label(for: coordinator.settings.radialTrigger)).tag(choice)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()

                            if coordinator.settings.cursorIslandMouseTrigger == .customMouse {
                                MouseButtonRecorderPill(
                                    recorderID: "mouseCursorIsland",
                                    activeRecorderID: $activeRecorderID,
                                    displayString: coordinator.settings.cursorIslandCustomMouseDisplayString
                                ) { btn, mods in
                                    coordinator.updateSettings {
                                        $0.cursorIslandMouseTrigger = .customMouse
                                        $0.cursorIslandCustomMouseButton = btn
                                        $0.cursorIslandCustomMouseModifiers = mods
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                // 1. Loop Ring (Trackpad)
                controlSettingRow(L10n.t("快捷圆环", "Loop Ring")) {
                    HStack(spacing: 8) {
                        Picker(L10n.t("快捷圆环", "Loop Ring"), selection: appRingKeyboardChoiceBinding) {
                            ForEach(AppRingKeyboardChoice.allCases) { choice in
                                Text(choice.label).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()

                        if coordinator.settings.radialKeyboardMode == .modifierHold {
                            Picker(L10n.t("修饰键", "Modifier"), selection: Binding(
                                get: { coordinator.settings.radialModifierKey },
                                set: { val in coordinator.updateSettings { $0.radialModifierKey = val } }
                            )) {
                                ForEach(RadialModifierKey.allCases) { key in
                                    Text(key.label).tag(key)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        } else if coordinator.settings.radialKeyboardMode == .keyCombo {
                            ShortcutRecorderPill(
                                recorderID: "keyAppRing",
                                activeRecorderID: $activeRecorderID,
                                shortcut: coordinator.settings.radialKeyboardShortcut,
                                defaultShortcut: .optionQ,
                                isCustomized: coordinator.settings.radialKeyboardShortcut != .optionQ,
                                onRecord: { combo in
                                    coordinator.updateSettings { $0.radialKeyboardShortcut = combo }
                                },
                                onReset: {
                                    coordinator.updateSettings { $0.radialKeyboardShortcut = .optionQ }
                                }
                            )
                        }
                    }
                }

                // 2. Split Ring (Trackpad)
                controlSettingRow(L10n.t("分屏环", "Split Ring")) {
                    HStack(spacing: 8) {
                        Picker(L10n.t("分屏环", "Split Ring"), selection: splitKeyboardChoiceBinding) {
                            ForEach(SplitKeyboardChoice.allCases) { choice in
                                Text(choice.label).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()

                        if coordinator.settings.splitKeyboardMode == .modifierHold {
                            Picker(L10n.t("修饰键", "Modifier"), selection: Binding(
                                get: { coordinator.settings.splitModifierKey },
                                set: { val in coordinator.updateSettings { $0.splitModifierKey = val } }
                            )) {
                                ForEach(RadialModifierKey.allCases) { key in
                                    Text(key.label).tag(key)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        } else if coordinator.settings.splitKeyboardMode == .keyCombo {
                            ShortcutRecorderPill(
                                recorderID: "keySplitRing",
                                activeRecorderID: $activeRecorderID,
                                shortcut: coordinator.settings.effectiveSplitRingShortcut,
                                defaultShortcut: .optionS,
                                isCustomized: coordinator.settings.effectiveSplitRingShortcut != .optionS,
                                onRecord: { combo in
                                    coordinator.updateSettings {
                                        $0.splitRingShortcut = combo
                                        $0.splitRingHotkeyEnabled = true
                                    }
                                },
                                onReset: {
                                    coordinator.updateSettings {
                                        $0.splitRingShortcut = .optionS
                                        $0.splitRingHotkeyEnabled = true
                                    }
                                }
                            )
                        }
                    }
                }

                // 3. Cursor Island (Trackpad)
                if !coordinator.settings.cursorIslandEnabled {
                    controlSettingRow(L10n.t("光标岛", "Cursor Island")) {
                        Button(L10n.t("开启", "Enable")) {
                            coordinator.updateSettings { $0.cursorIslandEnabled = true }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                } else {
                    ShortcutRecorderRow(
                        recorderID: "cursorIsland",
                        activeRecorderID: $activeRecorderID,
                        title: L10n.t("光标岛", "Cursor Island"),
                        shortcut: coordinator.settings.effectiveCursorIslandShortcut,
                        defaultShortcut: .optionSpace,
                        isCustomized: (coordinator.settings.cursorIslandShortcut ?? .optionSpace) != .optionSpace,
                        onRecord: { combo in
                            coordinator.updateSettings {
                                $0.cursorIslandShortcut = combo
                                $0.cursorIslandEnabled = true
                            }
                        },
                        onReset: {
                            coordinator.updateSettings {
                                $0.cursorIslandShortcut = .optionSpace
                                $0.cursorIslandEnabled = true
                            }
                        }
                    )
                    .padding(.vertical, 3)
                }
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
                            Text(L10n.t("添加圆环应用", "Add Ring Apps"))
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
                                    .help(L10n.t("移出快捷圆环", "Remove from Loop Ring"))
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
                                        inIsland ? L10n.t("移出灵动岛常驻", "Unpin from Island") : L10n.t("同时固定到灵动岛", "Also Pin to Island"),
                                        systemImage: "dock.rectangle"
                                    )
                                }
                                Button(role: .destructive) {
                                    coordinator.setPinState(for: app, inRing: false)
                                } label: {
                                    Label(L10n.t("移出快捷圆环", "Remove from Loop Ring"), systemImage: "xmark.circle")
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

private struct ShortcutRecorderRow: View {
    let recorderID: String
    @Binding var activeRecorderID: String?
    let title: String
    let shortcut: CustomKeyCombo?
    let defaultShortcut: CustomKeyCombo?
    let isCustomized: Bool
    let onRecord: (CustomKeyCombo) -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            ShortcutRecorderPill(
                recorderID: recorderID,
                activeRecorderID: $activeRecorderID,
                shortcut: shortcut,
                defaultShortcut: defaultShortcut,
                isCustomized: isCustomized,
                onRecord: onRecord,
                onReset: onReset
            )
        }
    }
}

private struct ShortcutRecorderPill: View {
    let recorderID: String
    @Binding var activeRecorderID: String?
    let shortcut: CustomKeyCombo?
    let defaultShortcut: CustomKeyCombo?
    let isCustomized: Bool
    let onRecord: (CustomKeyCombo) -> Void
    let onReset: () -> Void

    @State private var monitor: Any?

    private var isRecording: Bool { activeRecorderID == recorderID }

    private var displayLabel: String {
        if isRecording {
            return L10n.t("请按快捷键…", "Press Shortcut…")
        }
        return shortcut?.displayString ?? L10n.t("无", "None")
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(displayLabel)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(isRecording ? Color.accentColor : (shortcut == nil ? Color.secondary : Color.primary))
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.secondary.opacity(0.25),
                                lineWidth: isRecording ? 1.2 : 0.75
                            )
                    )
            }
            .buttonStyle(.plain)

            if isCustomized && !isRecording {
                Button(action: onReset) {
                    Image(systemName: defaultShortcut == nil ? "xmark.circle" : "arrow.counterclockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(
                    defaultShortcut.map { L10n.t("恢复默认（\($0.displayString)）", "Reset to Default (\($0.displayString))") }
                        ?? L10n.t("清除快捷键（设为无）", "Clear Shortcut (None)")
                )
            }
        }
        .onChange(of: activeRecorderID) { _, newID in
            if newID != recorderID {
                cleanupMonitor()
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        cleanupMonitor()
        activeRecorderID = recorderID
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = recorderPortableModifiers(from: event.modifierFlags)
            if event.keyCode == 53 && mods == 0 {
                stopRecording()
                return nil
            }
            let combo = CustomKeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
            guard combo.isValidShortcut else {
                NSSound.beep()
                return nil
            }
            onRecord(combo)
            stopRecording()
            return nil
        }
    }

    private func cleanupMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    private func stopRecording() {
        cleanupMonitor()
        if activeRecorderID == recorderID {
            activeRecorderID = nil
        }
    }
}

private struct MouseButtonRecorderPill: View {
    let recorderID: String
    @Binding var activeRecorderID: String?
    let displayString: String
    let onRecord: (Int, UInt32) -> Void

    @State private var monitor: Any?

    private var isRecording: Bool { activeRecorderID == recorderID }

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? L10n.t("请按鼠标键…", "Press Button…") : displayString)
                .font(.system(.callout, design: .rounded).weight(.medium))
                .monospacedDigit()
                .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isRecording ? Color.accentColor : Color.secondary.opacity(0.25),
                            lineWidth: isRecording ? 1.2 : 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .onChange(of: activeRecorderID) { _, newID in
            if newID != recorderID {
                cleanupMonitor()
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        cleanupMonitor()
        activeRecorderID = recorderID
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    stopRecording()
                    return nil
                }
                return event
            }
            let btn = (event.type == .rightMouseDown) ? 1 : event.buttonNumber
            let mods = recorderPortableModifiers(from: event.modifierFlags)
            onRecord(btn, mods)
            stopRecording()
            return nil
        }
    }

    private func cleanupMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    private func stopRecording() {
        cleanupMonitor()
        if activeRecorderID == recorderID {
            activeRecorderID = nil
        }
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
                    .help(L10n.t("最清透（类似 Dock 栏）", "Crystal Clear (Like Dock)"))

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
                    Text("iRing Dynamic Island")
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
                "切换到这些应用时暂时停用 iRing，避免影响画布中键、游戏或远程桌面。",
                "Temporarily disable iRing in these apps (e.g., canvas middle-click, games, or remote desktop)."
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

    @ViewBuilder
    var quickActionsSection: some View {
        Section(L10n.t("快捷操作", "Quick Actions")) {
            quickActionRow(
                title: L10n.t("多窗切换", "Switch Windows"),
                hint: L10n.t("停在浮岛图标上滚轮或双指滑动", "Scroll or swipe on Island icon")
            )
            quickActionRow(
                title: L10n.t("快速退出", "Quick Quit"),
                hint: L10n.t("圆环或浮岛悬停按 Q", "Hover in Ring or Island, press Q")
            )
        }
    }

    func quickActionRow(title: String, hint: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(hint)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: iRingDesignTokens.Radius.xs, style: .continuous)
                        .fill(Color.secondary.opacity(0.12))
                )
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
                    Button(L10n.t("前往授权", "Authorize")) {
                        coordinator.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if !healthy {
                    Button(L10n.t("重启生效", "Relaunch")) {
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
                        "当前处于密码输入保护状态，长按修饰键暂被系统暂停（离开密码框即恢复）",
                        "Password input protection active; modifier-hold paused by macOS until leaving password field"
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
