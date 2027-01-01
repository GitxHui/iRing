import iRingCore
import AppKit
import SwiftUI

@MainActor
public final class AppManagerWindowState: ObservableObject {
    @Published public var selectedTab: AppManagerTab = .island

    public init(selectedTab: AppManagerTab = .island) {
        self.selectedTab = selectedTab
    }
}

@MainActor
func openApplicationsPanel(coordinator: StageCoordinator, pinInIsland: Bool, pinInRing: Bool, list: DockAppList = .shared) {
    let panel = NSOpenPanel()
    panel.title = L10n.t("选择要添加到 iRing 的应用", "Choose Apps to Add to iRing")
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.directoryURL = URL(fileURLWithPath: "/Applications")

    if panel.runModal() == .OK {
        for url in panel.urls {
            if let item = coordinator.discovery.appItem(from: url) {
                coordinator.addApp(item, pinInIsland: pinInIsland, pinInRing: pinInRing, list: list)
            }
        }
    }
}

public struct AddAppSheetView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var windowState: AppManagerWindowState
    private let showsDoneButton: Bool
    let onClose: () -> Void

    @State private var showingInstalledPicker = false
    @State private var dockImportNotice: String? = nil
    @State private var noticeClearWork: DispatchWorkItem? = nil

    public init(
        coordinator: StageCoordinator,
        windowState: AppManagerWindowState,
        showsDoneButton: Bool = true,
        onClose: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.windowState = windowState
        self.showsDoneButton = showsDoneButton
        self.onClose = onClose
    }

    public var body: some View {
        let islandPinned = coordinator.islandPinnedApps
        let ringPinned = coordinator.ringPinnedApps

        VStack(spacing: 0) {
            compactHeaderBar(islandPinned: islandPinned, ringPinned: ringPinned)

            Divider()

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 14) {
                        DockAppsEditor(coordinator: coordinator, isEdge: true, embeddedInForm: false,
                                       isHighlighted: windowState.selectedTab == .island)
                            .id("edge_card")
                        DockAppsEditor(coordinator: coordinator, isEdge: false, embeddedInForm: false,
                                       isHighlighted: windowState.selectedTab == .island)

                        LoopRingVisualAppsEditor(
                            coordinator: coordinator,
                            showsPickFromListButton: false,
                            embeddedInForm: false,
                            highlightFocus: windowState.selectedTab == .ring
                        )
                        .id("ring_card")
                    }
                    .padding(14)
                }
                .onAppear {
                    if windowState.selectedTab == .ring {
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo("ring_card", anchor: .top)
                            }
                        }
                    }
                }
                .onChange(of: windowState.selectedTab) { _, newTab in
                    let targetID = (newTab == .ring) ? "ring_card" : "edge_card"
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(targetID, anchor: .top)
                    }
                }
            }
        }
        .sheet(isPresented: $showingInstalledPicker) {
            InstalledAppPickerSheet(coordinator: coordinator, target: .both) {
                openApplicationsPanel(
                    coordinator: coordinator,
                    pinInIsland: windowState.selectedTab == .island,
                    pinInRing: windowState.selectedTab == .ring
                )
            }
        }
    }

    // MARK: - 1. Compact Header Bar

    private func compactHeaderBar(islandPinned: [StageAppItem], ringPinned: [StageAppItem]) -> some View {
        HStack(spacing: 8) {
            if let notice = dockImportNotice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(L10n.t(
                    "固定 \(islandPinned.count) / 圆环 \(ringPinned.count)",
                    "\(islandPinned.count) Pinned / \(ringPinned.count) Loop"
                ))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            if coordinator.settings.edgeAppList == .shared {
                Button {
                    performDockImport(replaceIslandList: false)
                } label: {
                    Label(L10n.t("导入系统 Dock", "Import macOS Dock"), systemImage: "dock.arrow.down.rectangle")
                }
                .controlSize(.small)
                .fixedSize()
            }

            Button {
                showingInstalledPicker = true
            } label: {
                Label(L10n.t("从列表挑选…", "Pick from List…"), systemImage: "list.bullet.rectangle")
            }
            .controlSize(.small)
            .fixedSize()

            if showsDoneButton {
                Button(L10n.t("完成", "Done")) {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func performDockImport(replaceIslandList: Bool) {
        let result = coordinator.importSystemDockApps(replaceIslandList: replaceIslandList)
        let message = dockImportNoticeMessage(result: result, replaceIslandList: replaceIslandList)
        dockImportNotice = message
        noticeClearWork?.cancel()
        let work = DispatchWorkItem { dockImportNotice = nil }
        noticeClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }
}

private func dockImportNoticeMessage(result: StageCoordinator.DockImportResult, replaceIslandList: Bool) -> String {
    if result.totalInDock == 0 {
        return L10n.t("系统 Dock 中没有固定的应用", "No pinned apps found in macOS Dock")
    } else if replaceIslandList {
        return L10n.t(
            "已镜像 \(result.totalInDock) 个 Dock 应用",
            "Mirrored \(result.totalInDock) Dock apps"
        )
    } else if result.addedOrUpdated > 0 {
        return L10n.t(
            "已导入 \(result.addedOrUpdated) 个新应用",
            "Imported \(result.addedOrUpdated) apps"
        )
    } else {
        return L10n.t("系统 Dock 应用均已在列表中", "All Dock apps already pinned")
    }
}

// MARK: - Embedded Visual App Editors (Used by SettingsView & AddAppSheetView)

struct DockAppsEditor: View {
    @ObservedObject var coordinator: StageCoordinator
    let isEdge: Bool
    var embeddedInForm = true
    var isHighlighted = false

    @State private var showingPickerSheet = false
    @State private var dockImportNotice: String?
    @State private var noticeClearWork: DispatchWorkItem?

    private var list: DockAppList { isEdge ? coordinator.settings.edgeAppList : .shared }
    private var pins: [StageAppItem] { isEdge ? coordinator.edgePinnedApps : coordinator.islandPinnedApps }
    private var showsToolbar: Bool {
        if coordinator.settings.edgeAppList == .customEdge { return true }
        return embeddedInForm && (!isEdge || !coordinator.settings.cursorIslandEnabled)
    }

    var body: some View {
        let isHidden = isEdge ? coordinator.settings.dockShape == .radialOnly : !coordinator.settings.cursorIslandEnabled
        let content = VStack(alignment: .leading, spacing: 9) {
            if !embeddedInForm {
                HStack {
                    Label(isEdge ? L10n.t("边缘 Dock", "Edge Dock") : L10n.t("光标 Dock", "Cursor Dock"),
                          systemImage: isEdge ? "dock.rectangle" : "cursorarrow.motionlines")
                        .font(.headline)
                    if isHidden {
                        Button(L10n.t("开启", "Enable")) {
                            if isEdge {
                                coordinator.setDockShape(.dynamicIsland)
                            } else {
                                coordinator.updateSettings { $0.cursorIslandEnabled = true }
                            }
                        }.controlSize(.small)
                    }
                    Spacer()
                    if !showsToolbar { addButton }
                }
            }

            if isEdge && embeddedInForm {
                HStack {
                    Text(L10n.t("应用列表", "App List"))
                    Spacer()
                    Picker(L10n.t("应用列表", "App List"), selection: Binding(
                        get: { coordinator.settings.edgeAppList },
                        set: { coordinator.setEdgeAppList($0) }
                    )) {
                        Text(L10n.t("与光标 Dock 共用", "Shared with Cursor Dock")).tag(DockAppList.shared)
                        Text(L10n.t("自定义", "Custom")).tag(DockAppList.customEdge)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            if showsToolbar { toolbar }
            preview
                .opacity(isHidden ? 0.58 : 1)
        }
        .sheet(isPresented: $showingPickerSheet) {
            InstalledAppPickerSheet(coordinator: coordinator, target: .island, list: list) {
                openApplicationsPanel(coordinator: coordinator, pinInIsland: true, pinInRing: false, list: list)
            }
        }

        if embeddedInForm {
            content
        } else {
            content
                .padding(13)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isHighlighted && !isHidden ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.10),
                                  lineWidth: isHighlighted && !isHidden ? 1.25 : 0.8))
        }
    }

    private var addButton: some View {
        Button {
            showingPickerSheet = true
        } label: {
            Label(list == .customEdge ? L10n.t("选择应用", "Choose Apps") : L10n.t("添加应用", "Add Apps"),
                  systemImage: list == .customEdge ? "checklist" : "plus")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder
    private var toolbar: some View {
        HStack(spacing: 6) {
            if let notice = dockImportNotice {
                Text(notice)
                    .font(.caption.weight(.medium))
            } else {
                let count = pins.count
                let shown = list == .customEdge ? coordinator.displayedApps.count : count
                Text(list == .shared ? L10n.t("已固定 \(count) 个应用", "\(count) pinned apps")
                     : shown == count ? L10n.t("已选择 \(count) 个应用", "\(count) selected")
                     : L10n.t("已选 \(count) 个，显示 \(shown) 个", "\(count) selected, \(shown) shown"))
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                let result = coordinator.importSystemDockApps(list: list)
                dockImportNotice = dockImportNoticeMessage(result: result, replaceIslandList: false)
                noticeClearWork?.cancel()
                let work = DispatchWorkItem { dockImportNotice = nil }
                noticeClearWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
            } label: {
                Label(L10n.t("导入系统 Dock", "Import macOS Dock"), systemImage: "dock.arrow.down.rectangle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            addButton
        }
        if list == .shared && !coordinator.settings.ignoredRunningBundleIDs.isEmpty {
            let count = coordinator.settings.ignoredRunningBundleIDs.count
            Button(L10n.t("恢复已忽略的应用 (\(count))", "Restore ignored apps (\(count))")) {
                coordinator.clearIgnoredRunningApps()
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
    }

    private var preview: some View {
        let groups = isEdge ? coordinator.edgeIslandZoneGroups : coordinator.cursorIslandZoneGroups
        let style: IslandCapsuleVisualStyle = !isEdge ? .cursor
            : coordinator.settings.islandFloats ? .floating
            : coordinator.settings.islandPosition == .bottom ? .edgeBottom : .edgeTop
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return IslandZoneCapsuleStage(
            coordinator: coordinator,
            groups: groups,
            style: style,
            list: list,
            emptyMessage: emptyMessage,
            onAddTap: { showingPickerSheet = true }
        )
        .overlay(alignment: .bottom) {
            if !isEdge {
                Image(nsImage: NSCursor.arrow.image)
                    .offset(x: 5, y: 18)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, style == .edgeTop ? 0 : 16)
        .padding(.bottom, style == .edgeBottom ? 0 : 20)
        .background {
            DesktopWallpaperBackdrop {
                LinearGradient(
                    colors: [Color(red: 0.22, green: 0.42, blue: 0.72), Color(red: 0.46, green: 0.38, blue: 0.66)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8))
    }

    private var emptyMessage: String {
        if !pins.isEmpty {
            let zones = isEdge ? coordinator.settings.edgeIslandZones : coordinator.settings.cursorIslandZones
            if zones == [.pinnedStopped] { return L10n.t("固定的应用均在运行", "All pinned apps are running") }
            if !zones.contains(.pinnedStopped) { return L10n.t("暂无运行中的应用", "No apps running") }
        }
        return L10n.t("添加应用", "Add Apps")
    }
}

struct LoopRingVisualAppsEditor: View {
    @ObservedObject var coordinator: StageCoordinator
    var showsPickFromListButton: Bool = true
    var embeddedInForm: Bool = true
    var highlightFocus: Bool = false

    @State private var showingPickerSheet = false

    var body: some View {
        let displayedRingApps = coordinator.ringEditorApps
        let runningCount = displayedRingApps.filter { coordinator.isAppRunning($0.bundleIdentifier) }.count
        let hidesUnlaunched = (coordinator.settings.radialAppContent == .pinnedRunning)
        let themeColors = LoopThemeColors.colors(
            for: coordinator.settings,
            adaptiveIcon: nil,
            adaptiveCacheKey: nil
        )

        let countBadgeText: String = {
            if hidesUnlaunched && !displayedRingApps.isEmpty {
                return "\(runningCount)/\(displayedRingApps.count) \(L10n.t("已启动", "Running"))"
            }
            return embeddedInForm
                ? "\(displayedRingApps.count) \(L10n.t("个应用", "Apps"))"
                : "\(displayedRingApps.count)"
        }()

        let inner = VStack(alignment: .leading, spacing: 10) {
            if !embeddedInForm {
                HStack(spacing: 8) {
                    Image(systemName: "circle.circle")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(themeColors.primary)

                    Text(L10n.t("圆环应用", "Loop Apps"))
                        .font(.system(size: 13, weight: .semibold))

                    Text(countBadgeText)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.06))
                        )

                    Spacer(minLength: 4)
                }
            }

            InteractiveRingStage(
                coordinator: coordinator,
                ringApps: displayedRingApps,
                dimUnlaunched: hidesUnlaunched,
                countBadgeText: embeddedInForm ? countBadgeText : nil,
                themeColors: themeColors,
                onAddTap: {
                    showingPickerSheet = true
                }
            )
        }
        .sheet(isPresented: $showingPickerSheet) {
            InstalledAppPickerSheet(coordinator: coordinator, target: .ring) {
                openApplicationsPanel(coordinator: coordinator, pinInIsland: false, pinInRing: true)
            }
        }

        if embeddedInForm {
            inner
        } else {
            inner
                .padding(13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            highlightFocus ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.10),
                            lineWidth: highlightFocus ? 1.25 : 0.8
                        )
                )
        }
    }
}

// MARK: - Visual Island Capsule Stage (Shared by Edge & Cursor Islands)

private enum IslandCapsuleVisualStyle {
    case edgeTop
    case edgeBottom
    case floating
    case cursor
}

private struct IslandZoneCapsuleStage: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coordinator: StageCoordinator
    let groups: [IslandZoneGroup]
    let style: IslandCapsuleVisualStyle
    let list: DockAppList
    let emptyMessage: String
    let onAddTap: () -> Void

    private var isDark: Bool { coordinator.settings.dynamicIslandTheme != .appleGlass || colorScheme == .dark }
    private var cornerRadius: CGFloat { 24 }

    var body: some View {
        let rows = StageSettings.partitionCursorZoneGroups(groups, layoutStyle: coordinator.settings.floatingIslandLayoutStyle)
        VStack(spacing: 0) {
            if style == .cursor && rows.isDualRow {
                scrollableRow(rows.runningGroups)
                    .accessibilityLabel(L10n.t("运行中", "Running"))
                Rectangle()
                    .fill(isDark ? Color.white.opacity(0.18) : Color.primary.opacity(0.16))
                    .frame(height: 1)
                    .padding(.horizontal, 14)
                scrollableRow([IslandZoneGroup(zone: .pinnedStopped, apps: rows.stoppedApps)], compact: true)
                    .accessibilityLabel(L10n.t("未启动", "Stopped"))
            } else {
                scrollableRow(groups)
            }
        }
        .background { capsuleBackground }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func scrollableRow(_ row: [IslandZoneGroup], compact: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            capsuleRowContent(row, compact: compact)
            ScrollView(.horizontal, showsIndicators: false) {
                capsuleRowContent(row, compact: compact)
            }
            .fixedSize(horizontal: false, vertical: true)
            .mask {
                // Icons fade out at the ends rather than being cut off.
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 22)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 22)
                }
            }
        }
    }

    private func badgeLabel(for item: StageAppItem) -> String? {
        guard coordinator.settings.showNotificationBadges else { return nil }
        let apps = groups.flatMap(\.apps)
        func liveLabel(_ app: StageAppItem) -> String? {
            coordinator.runtimeInfo[app.bundleIdentifier]?.badgeLabel.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let live = liveLabel(item) { return live }
        // With nothing unread, one sample keeps the setting visible in the preview.
        guard !apps.contains(where: { liveLabel($0) != nil }) else { return nil }
        // The first match in the row, since later icons can be scrolled out of view.
        let sample = apps.first { Self.messagingApps.contains($0.bundleIdentifier) } ?? apps.first
        return sample?.bundleIdentifier == item.bundleIdentifier ? "3" : nil
    }

    private static let messagingApps: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tencent.xinWeChat", "com.tencent.qq",
        "com.electron.lark", "com.alibaba.DingTalkMac", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram"
    ]

    private func capsuleRowContent(_ groups: [IslandZoneGroup], compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 6) {
            if groups.isEmpty {
                Button(action: onAddTap) {
                    Text(emptyMessage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isDark ? Color.white.opacity(0.76) : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(isDark ? Color.white.opacity(0.08) : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.zone) { groupIndex, group in
                    if groupIndex > 0 {
                        Capsule()
                            .fill(isDark ? Color.white.opacity(0.24) : Color.primary.opacity(0.18))
                            .frame(width: 1.5, height: 26)
                            .padding(.horizontal, 3)
                    }

                    ForEach(group.apps, id: \.bundleIdentifier) { item in
                        IslandCapsuleIconCell(
                            coordinator: coordinator,
                            item: item,
                            isTransient: group.zone == .transientRunning,
                            isDarkSurface: isDark,
                            list: list,
                            dormantWhenStopped: style == .cursor,
                            iconSize: compact ? 26 : 34,
                            showRunningDot: style == .cursor && !compact && coordinator.settings.indicatorStyle != .hidden,
                            badgeLabel: badgeLabel(for: item)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, compact ? 6 : 8)
        .frame(minHeight: compact ? 44 : 56)
    }

    /// The same surface as the real Docks. An edge Dock runs past the edge, which squares off that side.
    private var capsuleBackground: some View {
        iRingRoundedGlassSurface(
            cornerRadius: cornerRadius,
            theme: coordinator.settings.dynamicIslandTheme,
            glassOpacity: coordinator.settings.clampedGlassOpacity
        )
        .padding(.top, style == .edgeTop ? -cornerRadius : 0)
        .padding(.bottom, style == .edgeBottom ? -cornerRadius : 0)
        .shadow(color: .black.opacity(isDark ? 0.26 : 0.14), radius: 8, y: 3)
    }
}

private struct IslandCapsuleIconCell: View {
    @ObservedObject var coordinator: StageCoordinator
    let item: StageAppItem
    let isTransient: Bool
    let isDarkSurface: Bool
    let list: DockAppList
    let dormantWhenStopped: Bool
    let iconSize: CGFloat
    let showRunningDot: Bool
    let badgeLabel: String?

    @State private var isHovered = false
    @State private var isDropTargeted = false

    private var dragPrefix: String { "island:\(list.rawValue):" }

    private var isRunning: Bool {
        coordinator.isAppRunning(item.bundleIdentifier)
    }

    var body: some View {
        let baseCell = VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: coordinator.discovery.icon(for: item))
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .dockIconDormancy(dormantWhenStopped && !isRunning && !isHovered)
                    .overlay(alignment: .topTrailing) {
                        // The remove button takes this corner on hover.
                        if let badgeLabel, !isHovered {
                            UnreadBadge(label: badgeLabel, iconSize: iconSize)
                                .transition(.scale(scale: 0.4).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.26, dampingFraction: 0.7), value: badgeLabel)
                    .padding(3)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.clear,
                                lineWidth: isDropTargeted ? 1.8 : 1.0
                            )
                    )
                    .scaleEffect(isHovered ? 1.12 : 1.0)
                    .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isHovered)

                if isHovered {
                    Button {
                        if !isTransient {
                            coordinator.setPinState(for: item, inIsland: false, list: list)
                        } else {
                            coordinator.ignoreRunningApp(bundleID: item.bundleIdentifier)
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.75))
                            .shadow(color: .black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                    }
                    .buttonStyle(.plain)
                    .offset(x: 3, y: -3)
                    .help(
                        !isTransient
                            ? L10n.t("取消固定", "Unpin")
                            : L10n.t("从列表隐藏", "Hide transient app")
                    )
                }
            }

            if showRunningDot {
                Circle()
                    .fill(
                        isRunning
                            ? (isDarkSurface ? Color.white.opacity(0.85) : Color.secondary.opacity(0.75))
                            : Color.clear
                    )
                    .frame(width: 4, height: 4)
            }
        }
        .help(
            isTransient
                ? "\(item.displayName) - \(L10n.t("临时运行", "Transient"))"
                : item.displayName
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if isTransient {
                Button {
                    coordinator.setPinState(for: item, inIsland: true, list: list)
                } label: {
                    Label(L10n.t("固定应用", "Pin App"), systemImage: "pin")
                }
                Button(role: .destructive) {
                    coordinator.ignoreRunningApp(bundleID: item.bundleIdentifier)
                } label: {
                    Label(L10n.t("从列表移除", "Remove from List"), systemImage: "eye.slash")
                }
            } else {
                let inRing = coordinator.isPinnedInRing(item.bundleIdentifier)
                Button {
                    coordinator.setPinState(for: item, inRing: !inRing)
                } label: {
                    Label(
                        inRing ? L10n.t("移出快捷圆环", "Remove from Loop") : L10n.t("加入快捷圆环", "Add to Loop"),
                        systemImage: "circle.circle"
                    )
                }
                Button(role: .destructive) {
                    coordinator.setPinState(for: item, inIsland: false, list: list)
                } label: {
                    Label(L10n.t("取消固定", "Unpin"), systemImage: "pin.slash")
                }
            }
        }

        if !isTransient {
            baseCell
                .draggable(dragPrefix + item.bundleIdentifier)
                .dropDestination(for: String.self) { dropped, _ in
                    guard let payload = dropped.first,
                          payload.hasPrefix(dragPrefix) else { return false }
                    let sourceID = String(payload.dropFirst(dragPrefix.count))
                    guard sourceID != item.bundleIdentifier else { return false }
                    withAnimation(.snappy(duration: 0.2)) {
                        coordinator.moveApp(fromBundleID: sourceID, toBundleID: item.bundleIdentifier, list: list)
                    }
                    return true
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
        } else {
            baseCell
        }
    }
}

// MARK: - Visual Interactive Ring Stage

private struct InteractiveRingStage: View {
    @ObservedObject var coordinator: StageCoordinator
    let ringApps: [StageAppItem]
    let dimUnlaunched: Bool
    let countBadgeText: String?
    let themeColors: (primary: Color, secondary: Color)
    let onAddTap: () -> Void

    private let orbitRadius: CGFloat = 88

    var body: some View {
        let orderedIDs = ringApps.map(\.bundleIdentifier)
        ZStack {
            // Styled donut ring
            Circle()
                .strokeBorder(
                    AngularGradient(
                        gradient: Gradient(colors: [
                            themeColors.primary.opacity(0.28),
                            themeColors.secondary.opacity(0.20),
                            themeColors.primary.opacity(0.26),
                            themeColors.secondary.opacity(0.18),
                            themeColors.primary.opacity(0.28)
                        ]),
                        center: .center
                    ),
                    lineWidth: 54
                )
                .frame(width: 230, height: 230)
                .overlay(
                    Circle()
                        .strokeBorder(themeColors.primary.opacity(0.45), lineWidth: 1)
                        .frame(width: 230, height: 230)
                )
                .overlay(
                    Circle()
                        .strokeBorder(themeColors.secondary.opacity(0.32), lineWidth: 0.8)
                        .frame(width: 122, height: 122)
                )

            // Center action
            if ringApps.isEmpty {
                Button(action: onAddTap) {
                    VStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 22))
                        Text(L10n.t("添加圆环应用", "Add Loop Apps"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(themeColors.primary)
                    .frame(width: 102, height: 102)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.88)))
                    .overlay(Circle().strokeBorder(themeColors.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
                .help(L10n.t("添加或管理圆环应用", "Add or manage Loop apps"))
            } else {
                Button(action: onAddTap) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(themeColors.primary)
                        .frame(width: 46, height: 46)
                        .background(
                            Circle()
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.95))
                                .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(themeColors.primary.opacity(0.42), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help(L10n.t("添加或管理圆环应用", "Add or manage Loop apps"))
            }

            // Orbital app icons
            ForEach(Array(ringApps.enumerated()), id: \.element.bundleIdentifier) { idx, item in
                let angle = -Double.pi / 2 + 2 * Double.pi * Double(idx) / Double(max(1, ringApps.count))
                let x = CGFloat(cos(angle)) * orbitRadius
                let y = CGFloat(sin(angle)) * orbitRadius

                RingOrbitIconCell(
                    coordinator: coordinator,
                    item: item,
                    dimUnlaunched: dimUnlaunched,
                    accentColor: themeColors.primary
                )
                .offset(x: x, y: y)
            }
        }
        .animation(
            coordinator.settings.ringAnimationSpeed.isInstant
                ? nil
                : .spring(response: 0.34, dampingFraction: 0.80),
            value: orderedIDs
        )
        .frame(maxWidth: .infinity)
        .frame(height: 264)
        .overlay(alignment: .topLeading) {
            if let countBadgeText {
                Text(countBadgeText)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
                    .padding(10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }
}

private struct RingOrbitIconCell: View {
    @ObservedObject var coordinator: StageCoordinator
    let item: StageAppItem
    let dimUnlaunched: Bool
    let accentColor: Color

    @State private var isHovered = false
    @State private var isDropTargeted = false

    private var isRunning: Bool {
        coordinator.isAppRunning(item.bundleIdentifier)
    }

    private var isDimmed: Bool {
        dimUnlaunched && !isRunning
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: coordinator.discovery.icon(for: item))
                .resizable()
                .scaledToFit()
                .frame(width: 38, height: 38)
                .padding(2)
                .opacity(isDimmed ? 0.38 : 1.0)
                .saturation(isDimmed ? 0.45 : 1.0)
                .animation(.easeInOut(duration: 0.2), value: isDimmed)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isDropTargeted ? accentColor.opacity(0.22) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isDropTargeted ? accentColor : Color.clear, lineWidth: 1.8)
                )
                .scaleEffect(isHovered ? 1.14 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isHovered)

            if isHovered {
                Button {
                    coordinator.setPinState(for: item, inRing: false)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.75))
                        .shadow(color: .black.opacity(0.35), radius: 1.5, x: 0, y: 1)
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
                .help(L10n.t("移出快捷圆环", "Remove from Loop"))
            }
        }
        .help(
            isDimmed
                ? item.displayName + L10n.t(" - 未启动（圆环中已隐藏）", " - Not running (hidden in ring)")
                : item.displayName
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            let inIsland = coordinator.isPinnedInIsland(item.bundleIdentifier)
            Button {
                coordinator.setPinState(for: item, inIsland: !inIsland)
            } label: {
                Label(
                    inIsland ? L10n.t("取消固定", "Unpin") : L10n.t("固定应用", "Pin App"),
                    systemImage: "dock.rectangle"
                )
            }
            Button(role: .destructive) {
                coordinator.setPinState(for: item, inRing: false)
            } label: {
                Label(L10n.t("移出快捷圆环", "Remove from Loop"), systemImage: "xmark.circle")
            }
        }
        .draggable("ring:\(item.bundleIdentifier)")
        .dropDestination(for: String.self) { dropped, _ in
            guard let payload = dropped.first,
                  payload.hasPrefix("ring:") else { return false }
            let sourceID = String(payload.dropFirst("ring:".count))
            guard sourceID != item.bundleIdentifier else { return false }
            withAnimation(.snappy(duration: 0.22)) {
                coordinator.moveRingApp(fromBundleID: sourceID, toBundleID: item.bundleIdentifier)
            }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

// MARK: - On-Demand Searchable Installed App Picker Modal

enum AppPickerTarget {
    case island
    case ring
    case both
}

struct InstalledAppPickerSheet: View {
    @ObservedObject var coordinator: StageCoordinator
    var target: AppPickerTarget = .both
    var list: DockAppList = .shared
    let onBrowseApplications: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var allInstalledApps: [StageAppItem] = []

    private var pickerTitle: String {
        if list == .customEdge { return L10n.t("边缘 Dock 的固定应用", "Edge Dock Pins") }
        if coordinator.settings.edgeAppList == .shared {
            return L10n.t("光标 Dock 与边缘 Dock 共用的固定应用", "Shared Cursor and Edge Dock Pins")
        }
        return L10n.t("光标 Dock 的固定应用", "Cursor Dock Pins")
    }

    private var searchPlaceholder: String {
        switch target {
        case .island:
            return L10n.t("搜索要固定的应用…", "Search apps to pin…")
        case .ring:
            return L10n.t("搜索应用添加到快捷圆环…", "Search apps to add to Loop…")
        case .both:
            return L10n.t("搜索本机已安装应用…", "Search installed apps…")
        }
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredApps: [StageAppItem] {
        guard !trimmedQuery.isEmpty else { return allInstalledApps }
        return allInstalledApps.filter {
            $0.displayName.lowercased().contains(trimmedQuery)
                || $0.bundleIdentifier.lowercased().contains(trimmedQuery)
        }
    }

    private func isAddedForTarget(_ item: StageAppItem) -> Bool {
        switch target {
        case .island:
            return coordinator.isPinnedInIsland(item.bundleIdentifier, list: list)
        case .ring:
            return coordinator.isPinnedInRing(item.bundleIdentifier)
        case .both:
            return coordinator.isPinnedInIsland(item.bundleIdentifier) || coordinator.isPinnedInRing(item.bundleIdentifier)
                || coordinator.isPinnedInIsland(item.bundleIdentifier, list: coordinator.settings.edgeAppList)
        }
    }

    private func toggleTargetPin(for item: StageAppItem) {
        switch target {
        case .island:
            coordinator.setPinState(for: item, inIsland: !coordinator.isPinnedInIsland(item.bundleIdentifier, list: list), list: list)
        case .ring:
            coordinator.setPinState(for: item, inRing: !coordinator.isPinnedInRing(item.bundleIdentifier))
        case .both:
            break
        }
    }

    var body: some View {
        let _ = coordinator.settings.language

        VStack(spacing: 0) {
            if target == .island {
                Text(pickerTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 14)
            }
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(searchPlaceholder, text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

                Button {
                    onBrowseApplications()
                } label: {
                    Label(L10n.t("浏览…", "Browse…"), systemImage: "folder")
                }
                .controlSize(.regular)
                .help(L10n.t("从磁盘目录手动选择 .app 应用", "Browse disk folders for .app bundles"))

                Button(L10n.t("完成", "Done")) {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)

            Divider()

            if filteredApps.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("未找到匹配的应用", "No matching apps found"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredApps, id: \.bundleIdentifier) { item in
                    installedAppRow(item: item)
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 460, idealHeight: 540)
        .onAppear {
            let scanned = coordinator.discovery.scanAllInstalledApps()
            allInstalledApps = scanned.sorted { lhs, rhs in
                let lAdded = isAddedForTarget(lhs)
                let rAdded = isAddedForTarget(rhs)
                if lAdded != rAdded { return lAdded }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
        }
    }

    @ViewBuilder
    private func installedAppRow(item: StageAppItem) -> some View {
        let inIsland = coordinator.isPinnedInIsland(item.bundleIdentifier, list: list)
        let inRing = coordinator.isPinnedInRing(item.bundleIdentifier)

        let rowContent = HStack(spacing: 10) {
            Image(nsImage: coordinator.discovery.icon(for: item))
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(item.bundleIdentifier)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            switch target {
            case .island:
                pickerLayerPill(
                    title: inIsland ? L10n.t("已添加", "Added") : L10n.t("添加", "Add"),
                    systemImage: inIsland ? "checkmark" : "plus",
                    isActive: inIsland
                ) {
                    toggleTargetPin(for: item)
                }
            case .ring:
                pickerLayerPill(
                    title: inRing ? L10n.t("已添加", "Added") : L10n.t("添加", "Add"),
                    systemImage: inRing ? "checkmark" : "plus",
                    isActive: inRing
                ) {
                    toggleTargetPin(for: item)
                }
            case .both:
                pickerLayerPill(
                    title: coordinator.settings.edgeAppList == .customEdge ? L10n.t("光标", "Cursor") : L10n.t("固定", "Pinned"),
                    systemImage: "dock.rectangle",
                    isActive: inIsland
                ) {
                    coordinator.setPinState(for: item, inIsland: !inIsland)
                }

                if coordinator.settings.edgeAppList == .customEdge {
                    let edgePin = coordinator.isPinnedInIsland(item.bundleIdentifier, list: .customEdge)
                    pickerLayerPill(title: L10n.t("边缘", "Edge"), systemImage: "dock.rectangle", isActive: edgePin) {
                        coordinator.setPinState(for: item, inIsland: !edgePin, list: .customEdge)
                    }
                }

                pickerLayerPill(
                    title: L10n.t("圆环", "Loop"),
                    systemImage: "circle.circle",
                    isActive: inRing
                ) {
                    coordinator.setPinState(for: item, inRing: !inRing)
                }
            }
        }
        .padding(.vertical, 2)

        if target == .both {
            rowContent
        } else {
            rowContent
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleTargetPin(for: item)
                }
        }
    }

    private func pickerLayerPill(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.14),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}
