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
func openApplicationsPanel(coordinator: StageCoordinator, pinInIsland: Bool, pinInRing: Bool) {
    let panel = NSOpenPanel()
    panel.title = L10n.t("选择要添加到 iRing 的应用", "Choose Apps to Add to iRing")
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.directoryURL = URL(fileURLWithPath: "/Applications")

    if panel.runModal() == .OK {
        for url in panel.urls {
            if let item = coordinator.discovery.appItem(from: url) {
                coordinator.addApp(item, pinInIsland: pinInIsland, pinInRing: pinInRing)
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
        let _ = coordinator.settings.language
        let islandPinned = coordinator.islandPinnedApps
        let ringPinned = coordinator.ringPinnedApps

        VStack(spacing: 0) {
            compactHeaderBar(islandPinned: islandPinned, ringPinned: ringPinned)

            Divider()

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 14) {
                        IslandsVisualAppsEditor(
                            coordinator: coordinator,
                            showsToolbar: false,
                            embeddedInForm: false,
                            highlightEdgeFocus: windowState.selectedTab == .island,
                            highlightCursorFocus: windowState.selectedTab == .island
                        )
                        .id("edge_card")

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
                    "常驻 \(islandPinned.count) / 圆环 \(ringPinned.count)",
                    "\(islandPinned.count) Pinned / \(ringPinned.count) Ring"
                ))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                performDockImport(replaceIslandList: false)
            } label: {
                Label(L10n.t("导入系统 Dock", "Import macOS Dock"), systemImage: "dock.arrow.down.rectangle")
            }
            .controlSize(.small)
            .fixedSize()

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
        return L10n.t("未读取到系统 Dock 常驻应用", "No pinned apps found in macOS Dock")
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

struct IslandsVisualAppsEditor: View {
    @ObservedObject var coordinator: StageCoordinator
    var showsToolbar: Bool = true
    var embeddedInForm: Bool = true
    var highlightEdgeFocus: Bool = false
    var highlightCursorFocus: Bool = false

    @State private var showingPickerSheet = false
    @State private var dockImportNotice: String? = nil
    @State private var noticeClearWork: DispatchWorkItem? = nil

    var body: some View {
        let islandPinned = coordinator.islandPinnedApps
        VStack(alignment: .leading, spacing: embeddedInForm ? 12 : 14) {
            if showsToolbar {
                HStack(spacing: 8) {
                    if let notice = dockImportNotice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                    } else {
                        Text("\(islandPinned.count) \(L10n.t("个固定", "Pinned"))")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }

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

                    Spacer()

                    HStack(spacing: 6) {
                        Button {
                            performDockImport(replaceIslandList: false)
                        } label: {
                            Label(L10n.t("导入系统 Dock", "Import Dock"), systemImage: "dock.arrow.down.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button {
                            showingPickerSheet = true
                        } label: {
                            Label(L10n.t("添加应用", "Add Apps"), systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
            }

            if coordinator.settings.dockShape == .dynamicIsland || !embeddedInForm {
                edgeIslandSection(islandPinned: islandPinned)
            }

            if coordinator.settings.cursorIslandEnabled || !embeddedInForm {
                cursorIslandSection
            }
        }
        .sheet(isPresented: $showingPickerSheet) {
            InstalledAppPickerSheet(coordinator: coordinator, target: .island) {
                openApplicationsPanel(coordinator: coordinator, pinInIsland: true, pinInRing: false)
            }
        }
    }

    private func edgeIslandSection(islandPinned: [StageAppItem]) -> some View {
        let isHidden = (coordinator.settings.dockShape == .radialOnly)
        let groups = coordinator.edgeIslandZoneGroups
        let zones = StageSettings.sanitizedZones(coordinator.settings.edgeIslandZones)

        return islandCardWrapper(isHighlighted: highlightEdgeFocus && !isHidden) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "dock.rectangle")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(isHidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))

                    Text(L10n.t("边缘岛", "Edge Island"))
                        .font(.system(size: 13, weight: .semibold))

                    if isHidden {
                        Text(L10n.t("已隐藏", "Hidden"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))

                        Button(L10n.t("开启", "Enable")) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                coordinator.setDockShape(.dynamicIsland)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    Spacer(minLength: 4)

                    if !embeddedInForm {
                        Button {
                            showingPickerSheet = true
                        } label: {
                            Label(L10n.t("添加应用", "Add Apps"), systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.12, green: 0.13, blue: 0.17).opacity(0.88),
                                    Color(red: 0.18, green: 0.20, blue: 0.26).opacity(0.66)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                        )

                    VStack(spacing: 0) {
                        Capsule()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 56, height: 4)
                            .padding(.top, 5)
                        Spacer(minLength: 0)
                    }

                    IslandZoneCapsuleStage(
                        coordinator: coordinator,
                        groups: groups,
                        style: .edgeDark,
                        emptyMessage: (!islandPinned.isEmpty && zones == [.pinnedStopped])
                            ? L10n.t("常驻均已运行", "All Pinned Running")
                            : L10n.t("点击 + 添加", "Click + to add"),
                        onAddTap: {
                            showingPickerSheet = true
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)
                }
                .opacity(isHidden ? 0.58 : 1.0)
            }
        }
    }

    private var cursorIslandSection: some View {
        let groups = coordinator.cursorIslandZoneGroups

        return islandCardWrapper(isHighlighted: highlightCursorFocus) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)

                    Text(L10n.t("光标岛", "Cursor Island"))
                        .font(.system(size: 13, weight: .semibold))

                    Spacer(minLength: 4)

                    if !embeddedInForm {
                        Button {
                            showingPickerSheet = true
                        } label: {
                            Label(L10n.t("添加应用", "Add Apps"), systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                        )

                    IslandZoneCapsuleStage(
                        coordinator: coordinator,
                        groups: groups,
                        style: .cursorFrosted,
                        emptyMessage: L10n.t("点击 + 添加", "Click + to add"),
                        onAddTap: {
                            showingPickerSheet = true
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)

                    Image(systemName: "cursorarrow")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary.opacity(0.75))
                        .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
                        .padding(7)
                }
            }
        }
    }

    @ViewBuilder
    private func islandCardWrapper<Content: View>(
        isHighlighted: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if embeddedInForm {
            content()
        } else {
            content()
                .padding(13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.10),
                            lineWidth: isHighlighted ? 1.25 : 0.8
                        )
                )
        }
    }

    private func performDockImport(replaceIslandList: Bool) {
        let result = coordinator.importSystemDockApps(replaceIslandList: replaceIslandList)
        dockImportNotice = dockImportNoticeMessage(result: result, replaceIslandList: replaceIslandList)
        noticeClearWork?.cancel()
        let work = DispatchWorkItem { dockImportNotice = nil }
        noticeClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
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

                    Text(L10n.t("圆环应用", "Ring Apps"))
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
    case edgeDark
    case cursorFrosted
}

private struct IslandZoneCapsuleStage: View {
    @ObservedObject var coordinator: StageCoordinator
    let groups: [IslandZoneGroup]
    let style: IslandCapsuleVisualStyle
    let emptyMessage: String
    let onAddTap: () -> Void

    private var isDark: Bool { style == .edgeDark }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            capsuleRowContent
            ScrollView(.horizontal, showsIndicators: false) {
                capsuleRowContent
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(capsuleBackground)
        .overlay(capsuleBorder)
        .shadow(color: .black.opacity(isDark ? 0.36 : 0.12), radius: isDark ? 10 : 8, x: 0, y: 4)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var capsuleRowContent: some View {
        HStack(spacing: 6) {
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
                            showRunningDot: style == .cursorFrosted
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 56)
    }

    @ViewBuilder
    private var capsuleBackground: some View {
        if isDark {
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.06, green: 0.07, blue: 0.09).opacity(0.95),
                            Color(red: 0.02, green: 0.025, blue: 0.035).opacity(0.98)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        } else {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
        }
    }

    private var capsuleBorder: some View {
        Capsule(style: .continuous)
            .strokeBorder(
                isDark ? Color.white.opacity(0.18) : Color.primary.opacity(0.14),
                lineWidth: 0.9
            )
    }
}

private struct IslandCapsuleIconCell: View {
    @ObservedObject var coordinator: StageCoordinator
    let item: StageAppItem
    let isTransient: Bool
    let isDarkSurface: Bool
    let showRunningDot: Bool

    @State private var isHovered = false
    @State private var isDropTargeted = false

    private var isPinnedInIsland: Bool {
        coordinator.isPinnedInIsland(item.bundleIdentifier)
    }

    private var isRunning: Bool {
        coordinator.runtimeInfo[item.bundleIdentifier]?.isRunning == true
            || coordinator.launchingBundleIDs.contains(item.bundleIdentifier)
    }

    var body: some View {
        let baseCell = VStack(spacing: 2) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: coordinator.discovery.icon(for: item))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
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
                        if isPinnedInIsland {
                            coordinator.setPinState(for: item, inIsland: false)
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
                        isPinnedInIsland
                            ? L10n.t("取消常驻", "Unpin from Island")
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
                    coordinator.addApp(item, pinInIsland: true, pinInRing: false)
                } label: {
                    Label(L10n.t("固定为常驻", "Pin to Island"), systemImage: "pin")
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
                        inRing ? L10n.t("移出快捷圆环", "Remove from Loop Ring") : L10n.t("同时加入快捷圆环", "Also Pin to Loop Ring"),
                        systemImage: "circle.circle"
                    )
                }
                Button(role: .destructive) {
                    coordinator.setPinState(for: item, inIsland: false)
                } label: {
                    Label(L10n.t("取消常驻", "Unpin from Island"), systemImage: "pin.slash")
                }
            }
        }

        if isPinnedInIsland {
            baseCell
                .draggable("island:\(item.bundleIdentifier)")
                .dropDestination(for: String.self) { dropped, _ in
                    guard let payload = dropped.first,
                          payload.hasPrefix("island:") else { return false }
                    let sourceID = String(payload.dropFirst("island:".count))
                    guard sourceID != item.bundleIdentifier else { return false }
                    withAnimation(.snappy(duration: 0.2)) {
                        coordinator.moveApp(fromBundleID: sourceID, toBundleID: item.bundleIdentifier)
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
                        Text(L10n.t("添加圆环应用", "Add Ring Apps"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(themeColors.primary)
                    .frame(width: 102, height: 102)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.88)))
                    .overlay(Circle().strokeBorder(themeColors.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
                .help(L10n.t("添加或管理圆环应用", "Add or manage Loop Ring apps"))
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
                .help(L10n.t("添加或管理圆环应用", "Add or manage Loop Ring apps"))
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
                .help(L10n.t("移出快捷圆环", "Remove from Loop Ring"))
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
                    inIsland ? L10n.t("移出灵动岛常驻", "Unpin from Island") : L10n.t("同时固定到灵动岛", "Also Pin to Island"),
                    systemImage: "dock.rectangle"
                )
            }
            Button(role: .destructive) {
                coordinator.setPinState(for: item, inRing: false)
            } label: {
                Label(L10n.t("移出快捷圆环", "Remove from Loop Ring"), systemImage: "xmark.circle")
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
    let onBrowseApplications: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var allInstalledApps: [StageAppItem] = []

    private var searchPlaceholder: String {
        switch target {
        case .island:
            return L10n.t("搜索应用添加到双岛…", "Search apps to add to Islands…")
        case .ring:
            return L10n.t("搜索应用添加到快捷圆环…", "Search apps to add to Loop Ring…")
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
            return coordinator.isPinnedInIsland(item.bundleIdentifier)
        case .ring:
            return coordinator.isPinnedInRing(item.bundleIdentifier)
        case .both:
            return coordinator.isPinnedInIsland(item.bundleIdentifier) || coordinator.isPinnedInRing(item.bundleIdentifier)
        }
    }

    private func toggleTargetPin(for item: StageAppItem) {
        switch target {
        case .island:
            coordinator.setPinState(for: item, inIsland: !coordinator.isPinnedInIsland(item.bundleIdentifier))
        case .ring:
            coordinator.setPinState(for: item, inRing: !coordinator.isPinnedInRing(item.bundleIdentifier))
        case .both:
            break
        }
    }

    var body: some View {
        let _ = coordinator.settings.language

        VStack(spacing: 0) {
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
        let inIsland = coordinator.isPinnedInIsland(item.bundleIdentifier)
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
                    title: L10n.t("常驻 (岛)", "Island"),
                    systemImage: "dock.rectangle",
                    isActive: inIsland
                ) {
                    coordinator.setPinState(for: item, inIsland: !inIsland)
                }

                pickerLayerPill(
                    title: L10n.t("圆环", "Ring"),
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
