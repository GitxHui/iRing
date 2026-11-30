import iRingCore
import AppKit
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case controls = "controls"
    case apps = "apps"
    case dynamicIsland = "dynamic_island"
    case radialRing = "radial_ring"
    case general = "general"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .controls: return L10n.t("操控与热键", "Controls")
        case .apps: return L10n.t("应用分层", "Apps")
        case .dynamicIsland: return L10n.t("灵动岛", "Dynamic Island")
        case .radialRing: return L10n.t("快捷圆环", "Loop Ring")
        case .general: return L10n.t("通用与窗口", "General")
        }
    }

    var icon: String {
        switch self {
        case .controls: return "command"
        case .apps: return "square.stack.3d.up"
        case .dynamicIsland: return "dock.rectangle"
        case .radialRing: return "circle.circle"
        case .general: return "gearshape"
        }
    }
}

/// Focused macOS native Settings window organized into 5 orthogonal tabs with progressive disclosure.
public struct SettingsView: View {
    @ObservedObject var coordinator: StageCoordinator
    @State private var selectedTab: SettingsTab = .controls
    @StateObject private var embeddedAppManagerState = AppManagerWindowState(selectedTab: .island)
    @State private var showCustomSplitTriggers: Bool = false
    @State private var showMoreGlobalShortcuts: Bool = false
    @State private var showIslandAdvanced: Bool = false
    @State private var showRingAdvanced: Bool = false
    @State private var activeRecorderID: String? = nil

    @State private var previewSelectedIndex: Int? = 0
    @State private var previewWedgeDegrees: Double = 0
    @State private var previewBurstUntil: Date = .distantPast
    @State private var previewRingShown: Bool = true
    @State private var previewReplayWork: DispatchWorkItem? = nil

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
        .onAppear {
            if coordinator.settings.splitMouseTrigger != .disabled
                || coordinator.settings.splitKeyboardMode != .disabled {
                showCustomSplitTriggers = true
            }
            if coordinator.settings.effectiveToggleShortcut != nil
                || coordinator.settings.numberSwitchModifier != .disabled {
                showMoreGlobalShortcuts = true
            }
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
        if selectedTab == .apps {
            VStack(spacing: 0) {
                if !coordinator.isAccessibilityTrusted {
                    accessibilityWarningBanner
                    Divider()
                }
                AddAppSheetView(
                    coordinator: coordinator,
                    windowState: embeddedAppManagerState,
                    showsDoneButton: false,
                    onClose: {}
                )
            }
        } else {
            Form {
                if !coordinator.isAccessibilityTrusted {
                    accessibilityWarningSection
                }

                switch selectedTab {
                case .controls:
                    controlsSections
                case .apps:
                    EmptyView()
                case .dynamicIsland:
                    dynamicIslandSections
                case .radialRing:
                    radialRingSections
                case .general:
                    generalSections
                }
            }
            .formStyle(.grouped)
        }
    }

    private var accessibilityWarningBanner: some View {
        accessibilityWarningContent
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(0.08))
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

    // MARK: - Tab 3: Dynamic Island & Cursor Island

    @ViewBuilder
    private var dynamicIslandSections: some View {
        let hasEdgeIsland = (coordinator.settings.dockShape == .dynamicIsland)
        let showsAppearanceControls = hasEdgeIsland || coordinator.settings.cursorIslandEnabled

        Section(L10n.t("形态与外观", "Appearance")) {
            Text(L10n.t(
                "顶边灵动岛与光标浮岛共享同一套外观皮肤、图标大小与应用规则。",
                "Edge Dynamic Island and Cursor Island share the same theme, size, and app source."
            ))
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(L10n.t("顶边显示模式", "Edge Display Mode"), selection: Binding(
                get: { coordinator.settings.dockShape },
                set: { val in coordinator.setDockShape(val) }
            )) {
                ForEach(DockShapeMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }

            if showsAppearanceControls {
                IslandThemeCardRow(
                    selectedTheme: coordinator.settings.dynamicIslandTheme,
                    onSelect: { theme in
                        coordinator.updateSettings { $0.dynamicIslandTheme = theme }
                    }
                )

                if coordinator.settings.dynamicIslandTheme == .appleGlass {
                    LiquidGlassClarityRow(coordinator: coordinator)
                }
            }

            if hasEdgeIsland {
                Picker(L10n.t("屏幕位置", "Position on Screen"), selection: Binding(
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

            if showsAppearanceControls {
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
        }

        Section(L10n.t("岛上应用", "Island Apps")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("显示内容", "App Source"))
                Picker(L10n.t("显示内容", "App Source"), selection: Binding(
                    get: { coordinator.settings.islandAppSource },
                    set: { val in coordinator.updateSettings { $0.islandAppSource = val } }
                )) {
                    ForEach(AppListSourceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(coordinator.settings.islandAppSource.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            HStack {
                Button {
                    embeddedAppManagerState.selectedTab = .island
                    selectedTab = .apps
                } label: {
                    Label(
                        L10n.t("管理常驻应用与排序", "Manage Pinned Apps & Order"),
                        systemImage: "square.stack.3d.up"
                    )
                }
                .controlSize(.small)

                Spacer()

                if !coordinator.settings.ignoredRunningBundleIDs.isEmpty {
                    Button(L10n.t(
                        "恢复已忽略 (\(coordinator.settings.ignoredRunningBundleIDs.count))",
                        "Restore Ignored (\(coordinator.settings.ignoredRunningBundleIDs.count))"
                    )) {
                        coordinator.clearIgnoredRunningApps()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        }

        if hasEdgeIsland {
            Section {
                DisclosureGroup(L10n.t("高级布局与交互细节", "Advanced Layout & Details"), isExpanded: $showIslandAdvanced) {
                    Picker(L10n.t("展开方向", "Expand Direction"), selection: Binding(
                        get: { coordinator.settings.islandExpandAxis },
                        set: { val in coordinator.updateSettings { $0.islandExpandAxis = val } }
                    )) {
                        ForEach(IslandExpandAxis.allCases) { axis in
                            Text(axis.label).tag(axis)
                        }
                    }

                    if coordinator.settings.isExpandedIslandVertical {
                        let hRange: ClosedRange<Double> = 140...860
                        let liveH = min(hRange.upperBound, max(hRange.lowerBound, Double(coordinator.dockVisualLength.height)))
                        HStack {
                            Text(L10n.t("灵动岛长度", "Island Length"))
                            Slider(
                                value: Binding(
                                    get: {
                                        coordinator.settings.islandCustomHeight > 1
                                            ? min(hRange.upperBound, max(hRange.lowerBound, coordinator.settings.islandCustomHeight))
                                            : liveH
                                    },
                                    set: { val in coordinator.updateSettings { $0.islandCustomHeight = round(val) } }
                                ),
                                in: hRange,
                                step: 10
                            )
                            .labelsHidden()
                            HStack(spacing: 4) {
                                Text(coordinator.settings.islandCustomHeight > 1 ? "\(Int(coordinator.settings.islandCustomHeight)) pt" : L10n.t("自动", "Auto"))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                if coordinator.settings.islandCustomHeight > 1 {
                                    Button(L10n.t("自动", "Auto")) {
                                        coordinator.updateSettings { $0.islandCustomHeight = 0 }
                                    }
                                    .buttonStyle(.borderless)
                                    .controlSize(.mini)
                                }
                            }
                            .frame(minWidth: 74, alignment: .trailing)
                        }
                    } else {
                        let minW: Double = (coordinator.settings.islandPosition == .top && coordinator.screenHasNotch)
                            ? max(220, Double(round(coordinator.screenNotchWidth + 40)))
                            : 140
                        let wRange: ClosedRange<Double> = minW...1000
                        let liveW = min(wRange.upperBound, max(wRange.lowerBound, Double(coordinator.dockVisualLength.width)))
                        HStack {
                            Text(L10n.t("灵动岛宽度", "Island Width"))
                            Slider(
                                value: Binding(
                                    get: {
                                        coordinator.settings.islandCustomWidth > 1
                                            ? min(wRange.upperBound, max(wRange.lowerBound, coordinator.settings.islandCustomWidth))
                                            : liveW
                                    },
                                    set: { val in coordinator.updateSettings { $0.islandCustomWidth = round(val) } }
                                ),
                                in: wRange,
                                step: 10
                            )
                            .labelsHidden()
                            HStack(spacing: 4) {
                                Text(coordinator.settings.islandCustomWidth > 1 ? "\(Int(coordinator.settings.islandCustomWidth)) pt" : L10n.t("自动", "Auto"))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                if coordinator.settings.islandCustomWidth > 1 {
                                    Button(L10n.t("自动", "Auto")) {
                                        coordinator.updateSettings { $0.islandCustomWidth = 0 }
                                    }
                                    .buttonStyle(.borderless)
                                    .controlSize(.mini)
                                }
                            }
                            .frame(minWidth: 74, alignment: .trailing)
                        }
                    }

                    Picker(L10n.t("运行指示灯", "Running App Indicator"), selection: Binding(
                        get: { coordinator.settings.indicatorStyle },
                        set: { val in coordinator.updateSettings { $0.indicatorStyle = val } }
                    )) {
                        ForEach(IndicatorStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }

                    if coordinator.settings.indicatorStyle != .hidden {
                        Picker(L10n.t("指示灯颜色", "Indicator Color"), selection: Binding(
                            get: { coordinator.settings.indicatorColor },
                            set: { val in coordinator.updateSettings { $0.indicatorColor = val } }
                        )) {
                            ForEach(IndicatorColorPreset.allCases) { preset in
                                Text(preset.label).tag(preset)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Picker(L10n.t("滚轮操作", "Scroll Wheel"), selection: Binding(
                            get: { coordinator.settings.scrollWheelBehavior },
                            set: { val in coordinator.updateSettings { $0.scrollWheelBehavior = val } }
                        )) {
                            ForEach(ScrollWheelBehavior.allCases) { behavior in
                                Text(behavior.label).tag(behavior)
                            }
                        }
                        Text(coordinator.settings.scrollWheelBehavior.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    animationSpeedSlider(
                        title: L10n.t("灵动岛动画速度", "Island Animation Speed"),
                        selection: Binding(
                            get: { coordinator.settings.islandAnimationSpeed },
                            set: { val in coordinator.updateSettings { $0.islandAnimationSpeed = val } }
                        )
                    )

                    Toggle(L10n.t("打开时图标弹跳", "Animate Opening Apps"), isOn: Binding(
                        get: { coordinator.settings.animateOpeningApps },
                        set: { val in coordinator.updateSettings { $0.animateOpeningApps = val } }
                    ))

                    Text(L10n.t(
                        "拖动顶边灵动岛留白处即可吸附到上下左右边缘，或直接拖到其他显示器。",
                        "Drag empty space on the island to snap to any screen edge or move across displays."
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Tab 4: Loop Radial Ring

    @ViewBuilder
    private var radialRingSections: some View {
        Section(L10n.t("外观与特效", "Appearance & Effects")) {
            loopLivePreviewCard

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
                    Label(style.label, systemImage: style.symbolName).tag(style)
                }
            }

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

            if coordinator.settings.radialTheme == .adaptiveApp {
                Text(L10n.t(
                    "圆环与预览框颜色会随指向的应用图标自动变化。",
                    "Ring and preview colors automatically adapt to the pointed app's icon."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if coordinator.settings.radialTheme == .custom {
                HStack {
                    Text(L10n.t("自定义颜色", "Custom Color"))
                    Spacer()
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

            HStack(spacing: 8) {
                Picker(L10n.t("出现方式", "Appear Animation"), selection: Binding(
                    get: { coordinator.settings.appearAnimationStyle },
                    set: { val in
                        coordinator.updateSettings { $0.appearAnimationStyle = val }
                        replayPreviewAppearAnimation(for: val)
                    }
                )) {
                    ForEach(AppearAnimationStyle.allCases) { style in
                        Label(style.label, systemImage: style.symbolName).tag(style)
                    }
                }

                Button {
                    replayPreviewAppearAnimation(for: coordinator.settings.appearAnimationStyle)
                } label: {
                    Label(L10n.t("重播", "Replay"), systemImage: "arrow.counterclockwise")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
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
                    Label(style.label, systemImage: style.symbolName).tag(style)
                }
            }

            DisclosureGroup(L10n.t("尺寸与速度微调", "Size & Speed Fine-Tuning"), isExpanded: $showRingAdvanced) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.t("色彩浓度", "Color Intensity"))
                        Spacer()
                        Text("\(Int(round(coordinator.settings.ringColorDepth * 100)))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { coordinator.settings.ringColorDepth },
                            set: { val in
                                previewBurstUntil = Date().addingTimeInterval(0.6)
                                coordinator.updateSettings { $0.ringColorDepth = (val * 20).rounded() / 20 }
                            }
                        ),
                        in: 0.25...1.0,
                        step: 0.05
                    ) {
                        EmptyView()
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 2)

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

                animationSpeedSlider(
                    title: L10n.t("圆环动画速度", "Ring Animation Speed"),
                    selection: Binding(
                        get: { coordinator.settings.ringAnimationSpeed },
                        set: { val in coordinator.updateSettings { $0.ringAnimationSpeed = val } }
                    )
                )
            }
        }

        Section(L10n.t("圆环应用", "Ring Apps")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("圆环内容", "Ring Content"))
                Picker(L10n.t("圆环内容", "Ring Content"), selection: Binding(
                    get: { coordinator.settings.radialAppContent },
                    set: { val in coordinator.updateSettings { $0.radialAppContent = val } }
                )) {
                    ForEach(RadialAppContentMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(coordinator.settings.radialAppContent.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            if coordinator.settings.radialAppContent != .runningAll {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("时钟排序", "Clock Order"))
                    Picker(L10n.t("时钟排序", "Clock Order"), selection: Binding(
                        get: { coordinator.settings.radialAppOrderMode },
                        set: { val in coordinator.updateSettings { $0.radialAppOrderMode = val } }
                    )) {
                        ForEach(RadialAppOrderMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(
                        coordinator.settings.radialAppOrderMode == .frequentFirst
                            ? L10n.t(
                                "按最近常用频次从 12 点位置起顺时针排列，越常用越靠前。",
                                "Orders apps clockwise from 12 o'clock by recent usage frequency, most used first."
                            )
                            : L10n.t(
                                "独立于灵动岛顺序，按圆环清单固定在 12 点顺时针方位，启停不移位。",
                                "Independent of Dynamic Island order; locks Ring favorites clockwise from 12 o'clock."
                            )
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            } else {
                HStack {
                    Text(L10n.t("圆环最多显示数量", "Max Ring Apps"))
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.settings.radialMaxAppCount) },
                            set: { val in coordinator.updateSettings { $0.radialMaxAppCount = Int(round(val)) } }
                        ),
                        in: 6...16,
                        step: 1
                    )
                    Text("\(coordinator.settings.radialMaxAppCount)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }

            Button {
                embeddedAppManagerState.selectedTab = .ring
                selectedTab = .apps
            } label: {
                Label(
                    L10n.t("管理圆环极高频与时钟方位", "Manage Ring Favorites & Clock Order"),
                    systemImage: "circle.grid.cross"
                )
            }
            .controlSize(.small)
        }
    }

    // MARK: - Tab 5: General & Windows

    @ViewBuilder
    private var generalSections: some View {
        Section(L10n.t("系统基础", "System")) {
            Picker(L10n.t("语言", "Language"), selection: Binding(
                get: { coordinator.settings.language },
                set: { val in coordinator.updateSettings { $0.language = val } }
            )) {
                ForEach(AppLanguage.allCases) { lang in
                    Text(lang.label).tag(lang)
                }
            }

            Toggle(L10n.t("开机自启动", "Launch at Login"), isOn: Binding(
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
                        "隐藏后可在灵动岛右键，或重新打开 iRing.app 进入偏好设置。",
                        "Right-click the Dynamic Island or reopen iRing.app to access Settings."
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(L10n.t("同步未读消息红点", "Sync Unread Badges"), isOn: Binding(
                get: { coordinator.settings.showNotificationBadges },
                set: { val in
                    coordinator.updateSettings { $0.showNotificationBadges = val }
                    coordinator.refreshRuntimeInfo()
                }
            ))

            HStack {
                Text(L10n.t("新手教程", "Walkthrough"))
                Spacer()
                Button(L10n.t("重新观看入门引导", "Replay Onboarding")) {
                    coordinator.onReplayOnboardingRequested?()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("外观模式", "Appearance"))
                    Spacer()
                    Picker(L10n.t("外观模式", "Appearance"), selection: Binding(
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

                Text(L10n.t(
                    "夜间模式自动针对灵动岛、光标浮岛、圆环、分屏预览与角标进行低眩光视觉调校。",
                    "Dark Mode automatically applies low-glare optical tuning across islands, rings, previews & badges."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }

        Section(L10n.t("动效与感官反馈", "Motion & Feedback")) {
            let isCleanMode = coordinator.settings.isCleanModePreset
            let isVividMotion = coordinator.settings.isVividMotionPreset
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("体验预设", "Experience Preset"))
                    Spacer()
                    Text(
                        isCleanMode
                            ? L10n.t("简洁模式", "Clean Mode")
                            : (isVividMotion ? L10n.t("灵动模式", "Vivid") : L10n.t("自定义", "Custom"))
                    )
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.16)))
                }

                HStack(spacing: 10) {
                    Button {
                        coordinator.updateSettings { $0.applyVividMotionPreset() }
                    } label: {
                        Label(L10n.t("灵动模式", "Vivid Mode"), systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isVividMotion ? .accentColor : .secondary.opacity(0.35))

                    Button {
                        coordinator.updateSettings { $0.applyCleanModePreset() }
                    } label: {
                        Label(L10n.t("简洁模式", "Clean Mode"), systemImage: "bolt.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isCleanMode ? .accentColor : .secondary.opacity(0.35))
                }

                Text(
                    isCleanMode
                        ? L10n.t(
                            "简洁模式已启用：关闭粒子、悬停放大、弹跳与浮岛音效扫光，专注极速跟手。",
                            "Clean Mode active: disables particles, magnification, bounce, sound & glint for pure speed."
                        )
                        : L10n.t(
                            "一键切换：灵动模式保留全套粒子与玻璃光影；简洁模式关闭修饰动效与音效，极速干脆。",
                            "Vivid keeps full particles & optical flair; Clean Mode turns off decorative motion & sound for pure speed."
                        )
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Toggle(L10n.t("触控板震动反馈", "Trackpad Haptic Feedback"), isOn: Binding(
                get: { coordinator.settings.radialHapticsEnabled },
                set: { val in coordinator.updateSettings { $0.radialHapticsEnabled = val } }
            ))

            Toggle(L10n.t("光标浮岛交互音效", "Cursor Island Sound Effects"), isOn: Binding(
                get: { coordinator.settings.cursorIslandSoundEffects },
                set: { val in coordinator.updateSettings { $0.cursorIslandSoundEffects = val } }
            ))

            Toggle(L10n.t("窗口平滑过渡动画", "Smooth Window Transitions"), isOn: Binding(
                get: { coordinator.settings.smoothWindowTransitions },
                set: { val in coordinator.updateSettings { $0.smoothWindowTransitions = val } }
            ))
        }

        Section(L10n.t("窗口与多屏策略", "Windows & Multi-Display")) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(L10n.t("单窗专注模式", "Single-Window Focus"), isOn: Binding(
                    get: { coordinator.settings.hideInactiveStagedApps },
                    set: { val in coordinator.updateSettings { $0.hideInactiveStagedApps = val } }
                ))
                Text(L10n.t(
                    "切换应用时自动隐藏同一块屏幕上的其他应用（不影响另一块屏幕）。",
                    "Hides other apps on the same display when switching (other displays stay visible)."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L10n.t("切窗时自动铺满屏幕", "Auto-Fit Window on Switch"), isOn: Binding(
                    get: { coordinator.settings.autoFitWindowOnSwitch },
                    set: { val in
                        coordinator.updateSettings {
                            $0.autoFitWindowOnSwitch = val
                            $0.syncLegacyMultiScreenPolicy()
                        }
                    }
                ))
                Text(L10n.t(
                    "关闭时只切应用，不改变窗口大小和位置；开启时自动缩放到铺满屏幕。",
                    "Off: focuses without changing window size or position. On: resizes windows to fit the screen when switching."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L10n.t("多屏时将应用拉回当前屏幕", "Pull Apps from Other Displays"), isOn: Binding(
                    get: { coordinator.settings.pullCrossScreenAppsToIsland },
                    set: { val in
                        coordinator.updateSettings {
                            $0.pullCrossScreenAppsToIsland = val
                            $0.syncLegacyMultiScreenPolicy()
                        }
                    }
                ))
                Text(L10n.t(
                    "关闭时副屏应用留在副屏激活，不跨屏乱跑；开启时统一拉回灵动岛所在屏幕。",
                    "Off: activates apps on their own display. On: pulls switched apps onto the Dynamic Island's display."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Toggle(L10n.t("切窗时鼠标自动跟随", "Move Cursor to Switched Window"), isOn: Binding(
                get: { coordinator.settings.moveCursorWithWindow },
                set: { val in coordinator.updateSettings { $0.moveCursorWithWindow = val } }
            ))

            Toggle(L10n.t("分屏时显示落点预览框", "Show Split Target Preview"), isOn: Binding(
                get: { coordinator.settings.showRadialPreview },
                set: { val in coordinator.updateSettings { $0.showRadialPreview = val } }
            ))
        }

        if coordinator.isAccessibilityTrusted {
            Section(L10n.t("权限状态", "Permissions")) {
                HStack {
                    Label(L10n.t("辅助功能权限已就绪", "Accessibility Permission Ready"), systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button(L10n.t("重新检测", "Recheck")) {
                        coordinator.refreshRuntimeInfo()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Tab 1: Controls & Shortcuts

    private var activeRingTriggerBadgeText: String {
        var parts: [String] = []
        switch coordinator.settings.radialKeyboardMode {
        case .modifierHold:
            let modText: String = switch coordinator.settings.radialModifierKey {
            case .leftOption: L10n.t("左 ⌥", "Left ⌥")
            case .leftControl: L10n.t("左 ⌃", "Left ⌃")
            case .fnKey: "Fn"
            case .rightOption: L10n.t("右 ⌥", "Right ⌥")
            case .rightCommand: L10n.t("右 ⌘", "Right ⌘")
            case .controlOption: "⌃⌥"
            }
            parts.append(modText)
        case .keyCombo:
            parts.append(coordinator.settings.radialKeyboardShortcut.displayString)
        case .disabled:
            break
        }

        switch coordinator.settings.radialTrigger {
        case .middleClickDrag: parts.append(L10n.t("中键", "Middle"))
        case .optionMiddleClick: parts.append(L10n.t("⌥中键", "⌥Middle"))
        case .optionRightDrag: parts.append(L10n.t("⌥右键", "⌥Right"))
        case .customMouse: parts.append(L10n.t("自定义键", "Mouse"))
        case .disabled: break
        }
        return parts.isEmpty ? L10n.t("未开启", "Off") : parts.joined(separator: " / ")
    }

    private var activeSplitTriggerBadgeInfo: (badge: String, isActive: Bool) {
        let s = coordinator.settings
        let optionTab = CustomKeyCombo(keyCode: 48, modifiers: CustomKeyCombo.modOption)
        let optionTabTaken = s.effectiveToggleShortcut == optionTab
            || s.effectiveCursorIslandShortcut == optionTab
            || s.activeRadialKeyboardShortcut == optionTab
            || s.activeSplitRingShortcut == optionTab

        var parts: [String] = []
        if !optionTabTaken {
            parts.append("⌥ Tab")
        }
        switch s.splitKeyboardMode {
        case .modifierHold:
            let modText: String = switch s.splitModifierKey {
            case .leftOption: L10n.t("左 ⌥", "Left ⌥")
            case .leftControl: L10n.t("左 ⌃", "Left ⌃")
            case .fnKey: "Fn"
            case .rightOption: L10n.t("右 ⌥", "Right ⌥")
            case .rightCommand: L10n.t("右 ⌘", "Right ⌘")
            case .controlOption: "⌃⌥"
            }
            parts.append(modText)
        case .keyCombo:
            if let combo = s.activeSplitRingShortcut {
                parts.append(combo.displayString)
            }
        case .disabled:
            break
        }
        switch s.splitMouseTrigger {
        case .optionMiddle: parts.append(L10n.t("⌥中键", "⌥Middle"))
        case .optionRight: parts.append(L10n.t("⌥右键", "⌥Right"))
        case .customMouse: parts.append(L10n.t("自定义键", "Mouse"))
        case .optionScroll, .disabled: break
        }
        let hasTwoFingerMouseChord = s.splitMouseTrigger == .disabled
            && (s.radialTrigger == .middleClickDrag || (s.radialTrigger == .customMouse && s.radialCustomMouseButton != 1))
        if hasTwoFingerMouseChord {
            let chordLabel = s.radialTrigger == .middleClickDrag
                ? L10n.t("中键+右键", "Mid+Right")
                : L10n.t("环内右键", "Ring Right")
            if s.radialKeyboardMode == .disabled {
                parts.insert(chordLabel, at: 0)
            } else {
                parts.append(chordLabel)
            }
        }
        let ringActive = activeRingTriggerBadgeText != L10n.t("未开启", "Off")
        if parts.isEmpty && ringActive {
            return (L10n.t("环内轻点", "Ring Tap"), true)
        }
        return (parts.isEmpty ? L10n.t("未开启", "Off") : parts.joined(separator: " / "), !parts.isEmpty)
    }

    private func trioCheatCard(icon: String, title: String, keyBadge: String, subtitle: String, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }

            Text(keyBadge)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.10))
                )
                .lineLimit(1)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                )
        )
    }

    @ViewBuilder
    private var radialTriggerControls: some View {
        Picker(L10n.t("手势 / 鼠标呼出", "Mouse / Trackpad Trigger"), selection: Binding(
            get: { coordinator.settings.radialTrigger },
            set: { val in coordinator.updateSettings { $0.radialTrigger = val } }
        )) {
            ForEach(RadialTriggerMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }

        if coordinator.settings.radialTrigger == .customMouse {
            MouseTriggerRecorderRow(
                recorderID: "mouseAppRing",
                activeRecorderID: $activeRecorderID,
                coordinator: coordinator
            )
        }

        Picker(L10n.t("键盘呼出方式", "Keyboard Trigger"), selection: Binding(
            get: { coordinator.settings.radialKeyboardMode },
            set: { val in coordinator.updateSettings { $0.radialKeyboardMode = val } }
        )) {
            ForEach(RadialKeyboardTriggerMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }

        if coordinator.settings.radialKeyboardMode == .keyCombo {
            ShortcutRecorderRow(
                recorderID: "keyAppRing",
                activeRecorderID: $activeRecorderID,
                title: L10n.t("切应用圆环快捷键", "App Ring Shortcut"),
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
        } else if coordinator.settings.radialKeyboardMode == .modifierHold {
            Picker(L10n.t("长按修饰键", "Hold Modifier Key"), selection: Binding(
                get: { coordinator.settings.radialModifierKey },
                set: { val in coordinator.updateSettings { $0.radialModifierKey = val } }
            )) {
                ForEach(RadialModifierKey.allCases) { key in
                    Text(key.label).tag(key)
                }
            }
        }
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

        Section(L10n.t("光标三联速查", "Cursor Trio")) {
            let splitBadgeInfo = activeSplitTriggerBadgeInfo
            HStack(spacing: 10) {
                trioCheatCard(
                    icon: "circle.circle",
                    title: L10n.t("极高频圆环", "App Ring"),
                    keyBadge: activeRingTriggerBadgeText,
                    subtitle: L10n.t("盲操秒切主力", "Blind flick"),
                    isActive: activeRingTriggerBadgeText != L10n.t("未开启", "Off")
                )
                trioCheatCard(
                    icon: "rectangle.split.2x1",
                    title: L10n.t("窗口分屏环", "Split Ring"),
                    keyBadge: splitBadgeInfo.badge,
                    subtitle: L10n.t("指向即 9 区分屏", "9-zone tile"),
                    isActive: splitBadgeInfo.isActive
                )
                trioCheatCard(
                    icon: "sparkles.rectangle.stack",
                    title: L10n.t("光标浮岛", "Cursor Island"),
                    keyBadge: coordinator.settings.effectiveCursorIslandShortcut?.displayString ?? L10n.t("已关闭", "Off"),
                    subtitle: L10n.t("全岛滑选与退出", "Slide & manage"),
                    isActive: coordinator.settings.cursorIslandEnabled
                )
            }
            .padding(.vertical, 2)
        }

        Section(L10n.t("操控预设", "Input Preset")) {
            let isTrackpadPreset = (coordinator.settings.radialKeyboardMode == .modifierHold)
            let isMousePreset = (coordinator.settings.radialKeyboardMode == .disabled && coordinator.settings.radialTrigger != .disabled)
            HStack(spacing: 10) {
                Button {
                    coordinator.updateSettings {
                        $0.radialKeyboardMode = .modifierHold
                        if $0.radialModifierKey == .rightOption || $0.radialModifierKey == .rightCommand {
                            $0.radialModifierKey = .leftOption
                        }
                        $0.splitKeyboardMode = .disabled
                        $0.splitRingHotkeyEnabled = false
                        $0.splitMouseTrigger = .disabled
                        $0.ringScrollResizeEnabled = true
                        $0.radialTrigger = .middleClickDrag
                    }
                } label: {
                    Label(L10n.t("触控板模式", "Trackpad Mode"), systemImage: "rectangle.and.hand.point.up.left")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(isTrackpadPreset ? .accentColor : .secondary.opacity(0.35))

                Button {
                    coordinator.updateSettings {
                        $0.radialTrigger = .middleClickDrag
                        $0.splitMouseTrigger = .disabled
                        $0.radialKeyboardMode = .disabled
                        $0.splitKeyboardMode = .disabled
                        $0.splitRingHotkeyEnabled = false
                        $0.ringScrollResizeEnabled = true
                    }
                } label: {
                    Label(L10n.t("鼠标模式", "Mouse Mode"), systemImage: "computermouse")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(isMousePreset ? .accentColor : .secondary.opacity(0.35))
            }
            .padding(.vertical, 2)
        }

        Section(L10n.t("三大核心入口", "Core Triggers")) {
            radialTriggerControls

            Toggle(L10n.t("圆环内滚轮 / 双指缩放窗口", "Scroll / Two-Finger Resize in Ring"), isOn: Binding(
                get: { coordinator.settings.ringScrollResizeEnabled },
                set: { val in coordinator.updateSettings { $0.ringScrollResizeEnabled = val } }
            ))

            Divider()

            Toggle(L10n.t("光标瞬移浮岛", "Cursor Island at Pointer"), isOn: Binding(
                get: { coordinator.settings.cursorIslandEnabled },
                set: { val in coordinator.updateSettings { $0.cursorIslandEnabled = val } }
            ))

            if coordinator.settings.cursorIslandEnabled {
                ShortcutRecorderRow(
                    recorderID: "cursorIsland",
                    activeRecorderID: $activeRecorderID,
                    title: L10n.t("召唤浮岛快捷键", "Cursor Island Shortcut"),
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
            }

            Divider()

            let supportsTwoFingerChord = coordinator.settings.radialTrigger == .middleClickDrag
                || (coordinator.settings.radialTrigger == .customMouse && coordinator.settings.radialCustomMouseButton != 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(L10n.t("窗口分屏环（通用）", "Split Ring (Universal)"))
                    Spacer()
                    Text("⌥ Tab")
                        .font(.system(.callout, design: .rounded).weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.secondary.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.75)
                        )

                    if supportsTwoFingerChord {
                        Text(coordinator.settings.radialTrigger == .middleClickDrag
                             ? L10n.t("中键 + 右键", "Mid + Right")
                             : L10n.t("环内轻点右键", "Ring + Right"))
                            .font(.system(.callout, design: .rounded).weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.30), lineWidth: 0.75)
                            )
                    }
                }
                if supportsTwoFingerChord {
                    Text(L10n.t(
                        "两指快捷：按住中键时轻点右键即可秒切分屏环（再次轻点切回），不弹右键菜单。",
                        "Two-finger chord: while holding Middle-Click, tap Right-Click to toggle Split Ring cleanly."
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)

            DisclosureGroup(L10n.t("自定义单独分屏按键（可选）", "Standalone Split Triggers (Optional)"), isExpanded: $showCustomSplitTriggers) {
                Picker(L10n.t("单独鼠标呼出", "Mouse Trigger"), selection: Binding(
                    get: { coordinator.settings.splitMouseTrigger },
                    set: { val in coordinator.updateSettings { $0.splitMouseTrigger = val } }
                )) {
                    ForEach(SplitMouseTriggerMode.selectableCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                if coordinator.settings.splitMouseTrigger == .customMouse {
                    SplitMouseTriggerRecorderRow(
                        recorderID: "mouseSplitRing",
                        activeRecorderID: $activeRecorderID,
                        coordinator: coordinator
                    )
                }

                Picker(L10n.t("单独键盘呼出", "Keyboard Trigger"), selection: Binding(
                    get: { coordinator.settings.splitKeyboardMode },
                    set: { val in
                        coordinator.updateSettings {
                            $0.splitKeyboardMode = val
                            $0.splitRingHotkeyEnabled = (val == .keyCombo)
                        }
                    }
                )) {
                    ForEach(RadialKeyboardTriggerMode.allCases) { mode in
                        Text(mode == .disabled ? L10n.t("无", "None") : mode.label).tag(mode)
                    }
                }

                if coordinator.settings.splitKeyboardMode == .modifierHold {
                    Picker(L10n.t("长按修饰键", "Hold Modifier Key"), selection: Binding(
                        get: { coordinator.settings.splitModifierKey },
                        set: { val in coordinator.updateSettings { $0.splitModifierKey = val } }
                    )) {
                        ForEach(RadialModifierKey.allCases) { key in
                            Text(key.label).tag(key)
                        }
                    }

                    Toggle(L10n.t("双击后按住触发（防误触）", "Double-Tap & Hold (Prevent Accidental Trigger)"), isOn: Binding(
                        get: { coordinator.settings.splitModifierDoubleTap },
                        set: { val in coordinator.updateSettings { $0.splitModifierDoubleTap = val } }
                    ))
                } else if coordinator.settings.splitKeyboardMode == .keyCombo {
                    ShortcutRecorderRow(
                        recorderID: "keySplitRing",
                        activeRecorderID: $activeRecorderID,
                        title: L10n.t("分屏圆环快捷键", "Split Ring Shortcut"),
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

        Section {
            DisclosureGroup(L10n.t("更多全局快捷键（隐藏顶边岛 / 数字切应用 1~9）", "More Shortcuts (Toggle Edge Island / 1–9)"), isExpanded: $showMoreGlobalShortcuts) {
                ShortcutRecorderRow(
                    recorderID: "toggleEdgeIsland",
                    activeRecorderID: $activeRecorderID,
                    title: L10n.t("显示 / 隐藏顶边灵动岛", "Toggle Edge Dynamic Island"),
                    shortcut: coordinator.settings.effectiveToggleShortcut,
                    defaultShortcut: nil,
                    isCustomized: coordinator.settings.effectiveToggleShortcut != nil,
                    onRecord: { combo in
                        coordinator.updateSettings { $0.customToggleShortcut = combo }
                    },
                    onReset: {
                        coordinator.updateSettings {
                            $0.customToggleShortcut = nil
                            $0.toggleHotkey = .disabled
                        }
                    }
                )

                VStack(alignment: .leading, spacing: 8) {
                    Picker(L10n.t("数字切应用 (1~9)", "Quick-Switch (1–9)"), selection: Binding(
                        get: { coordinator.settings.numberSwitchModifier },
                        set: { val in coordinator.updateSettings { $0.numberSwitchModifier = val } }
                    )) {
                        ForEach(NumberSwitchModifier.allCases) { mod in
                            Text(mod.label).tag(mod)
                        }
                    }

                    if coordinator.settings.numberSwitchModifier == .custom {
                        HStack(spacing: 6) {
                            Text(L10n.t("组合修饰键", "Modifiers"))
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            Spacer()
                            ForEach(
                                [
                                    (CustomKeyCombo.modControl, "⌃"),
                                    (CustomKeyCombo.modOption, "⌥"),
                                    (CustomKeyCombo.modShift, "⇧"),
                                    (CustomKeyCombo.modCommand, "⌘")
                                ],
                                id: \.0
                            ) { bit, glyph in
                                let isSelected = (coordinator.settings.customNumberSwitchModifiers & bit) != 0
                                Button {
                                    let current = coordinator.settings.customNumberSwitchModifiers
                                    let updated = isSelected ? (current & ~bit) : (current | bit)
                                    guard updated != 0 else {
                                        NSSound.beep()
                                        return
                                    }
                                    coordinator.updateSettings { $0.customNumberSwitchModifiers = updated }
                                } label: {
                                    Text(glyph)
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .frame(width: 30, height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                            if let prefix = coordinator.settings.effectiveNumberSwitchSymbolPrefix {
                                Text("\(prefix) 1~9")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 4)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Interactive Radial Preview Card

    private static func makeSampleBadgeIcon(symbolName: String, backgroundColor: NSColor) -> NSImage {
        let size = NSSize(width: 64, height: 64)
        let img = NSImage(size: size, flipped: false) { rect in
            let card = rect.insetBy(dx: 4, dy: 4)
            let path = NSBezierPath(roundedRect: card, xRadius: 13, yRadius: 13)
            backgroundColor.setFill()
            path.fill()
            if let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
                let tinted = sym.withSymbolConfiguration(cfg) ?? sym
                let symSize = tinted.size
                let drawRect = NSRect(
                    x: rect.midX - symSize.width * 0.5,
                    y: rect.midY - symSize.height * 0.5,
                    width: symSize.width,
                    height: symSize.height
                )
                tinted.draw(in: drawRect)
            }
            return true
        }
        return img
    }

    private var loopLivePreviewCard: some View {
        let previewItems: [LoopRadialRenderItem] = {
            if !coordinator.radialDisplayedApps.isEmpty {
                return coordinator.radialDisplayedApps.prefix(6).map {
                    LoopRadialRenderItem(
                        id: $0.bundleIdentifier,
                        name: $0.displayName,
                        icon: coordinator.discovery.icon(for: $0),
                        isRunning: coordinator.runtimeInfo[$0.bundleIdentifier]?.isRunning == true
                    )
                }
            }
            let syms: [(String, String, NSColor)] = [
                (L10n.t("访达", "Finder"), "folder.fill", NSColor(red: 0.12, green: 0.52, blue: 0.96, alpha: 1.0)),
                ("Safari", "safari.fill", NSColor(red: 0.08, green: 0.72, blue: 0.86, alpha: 1.0)),
                (L10n.t("备忘录", "Notes"), "note.text", NSColor(red: 0.96, green: 0.68, blue: 0.12, alpha: 1.0)),
                (L10n.t("终端", "Terminal"), "terminal.fill", NSColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0))
            ]
            return syms.enumerated().map { idx, item in
                let img = Self.makeSampleBadgeIcon(symbolName: item.1, backgroundColor: item.2)
                return LoopRadialRenderItem(id: "sample-\(idx)", name: item.0, icon: img, isRunning: idx < 2)
            }
        }()

        let safeSel: Int? = previewSelectedIndex.flatMap { $0 < previewItems.count ? $0 : 0 }
        let focusedPreviewItem = safeSel.flatMap { previewItems[$0] }
        let palette = LoopThemeColors.colors(
            for: coordinator.settings,
            adaptiveIcon: focusedPreviewItem?.icon,
            adaptiveCacheKey: focusedPreviewItem?.id
        )
        let colorAnimKey = coordinator.settings.radialTheme == .adaptiveApp
            ? (focusedPreviewItem?.id ?? "idle")
            : coordinator.settings.radialTheme.rawValue
        let panelSide = LoopRadialArtwork.panelSize(for: coordinator.settings)
        let fitScale = min(0.74, 196.0 / max(1, panelSide))

        return TimelineView(.periodic(from: .now, by: 0.45)) { ctx in
            let pStyle = coordinator.settings.effectiveParticleStyle
            let animatePreview = ctx.date < previewBurstUntil
                || coordinator.settings.radialStyle == .appleGlow
                || pStyle == .orbitalDust
                || pStyle == .auroraRibbon
                || pStyle.isVortexStyle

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
                .frame(width: panelSide, height: panelSide)
                .scaleEffect(fitScale)
                .frame(height: 204)

                VStack {
                    Spacer()
                    HStack {
                        Text(L10n.t("实时效果预览（点击触发粒子与转向）", "Live Preview (Click to trigger particles & rotate)"))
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
        .frame(height: 222)
        .contentShape(Rectangle())
        .onTapGesture {
            previewBurstUntil = Date().addingTimeInterval(0.95)
            let count = max(1, previewItems.count)
            let next: Int? = if let cur = safeSel {
                (cur + 1 < count) ? (cur + 1) : nil
            } else {
                0
            }
            if let nextIdx = next {
                let targetDeg = LoopRadialController.shortestTargetDegrees(
                    from: previewWedgeDegrees,
                    toIndex: nextIdx,
                    count: count
                )
                withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.8)) {
                    previewWedgeDegrees = targetDeg
                    previewSelectedIndex = nextIdx
                }
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    previewSelectedIndex = nil
                }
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

    @State private var monitor: Any?

    private var isRecording: Bool { activeRecorderID == recorderID }

    private var displayLabel: String {
        if isRecording {
            return L10n.t("请按下快捷键…", "Press Shortcut…")
        }
        return shortcut?.displayString ?? L10n.t("无", "None")
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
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

private struct MouseTriggerRecorderRow: View {
    let recorderID: String
    @Binding var activeRecorderID: String?
    @ObservedObject var coordinator: StageCoordinator
    @State private var monitor: Any?

    private var isRecording: Bool { activeRecorderID == recorderID }

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.t("鼠标触发键", "Mouse Trigger Button"))
            Spacer()
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? L10n.t("请按下鼠标中键 / 侧键…", "Press Middle or Side Mouse Button…") : coordinator.settings.customMouseTriggerDisplayString)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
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
            coordinator.updateSettings {
                $0.radialTrigger = .customMouse
                $0.radialCustomMouseButton = btn
                $0.radialCustomMouseModifiers = mods
            }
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

private struct SplitMouseTriggerRecorderRow: View {
    let recorderID: String
    @Binding var activeRecorderID: String?
    @ObservedObject var coordinator: StageCoordinator
    @State private var monitor: Any?

    private var isRecording: Bool { activeRecorderID == recorderID }

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.t("自定义分屏按键", "Custom Split Button"))
            Spacer()
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? L10n.t("请按修饰键 + 鼠标键…", "Press Modifier + Mouse Button…") : coordinator.settings.splitCustomMouseDisplayString)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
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
            coordinator.updateSettings {
                $0.splitMouseTrigger = .customMouse
                $0.splitCustomMouseButton = btn
                $0.splitCustomMouseModifiers = mods
            }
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
