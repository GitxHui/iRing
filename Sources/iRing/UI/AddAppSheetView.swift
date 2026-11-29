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

public struct AddAppSheetView: View {
    @ObservedObject var coordinator: StageCoordinator
    @ObservedObject var windowState: AppManagerWindowState
    private let showsDoneButton: Bool
    let onClose: () -> Void

    @State private var searchText = ""
    @State private var allInstalledApps: [StageAppItem] = []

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

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredInstalledApps: [StageAppItem] {
        guard !trimmedQuery.isEmpty else { return allInstalledApps }
        return allInstalledApps.filter {
            $0.displayName.lowercased().contains(trimmedQuery)
                || $0.bundleIdentifier.lowercased().contains(trimmedQuery)
        }
    }

    public var body: some View {
        let _ = coordinator.settings.language
        let islandPinned = coordinator.islandPinnedApps
        let ringPinned = coordinator.ringPinnedApps

        VStack(spacing: 0) {
            // Top segmented switcher + search/browse toolbar
            VStack(spacing: 10) {
                Picker("", selection: $windowState.selectedTab) {
                    Text(L10n.t("灵动岛（Dock 常驻 · \(islandPinned.count)）", "Dynamic Island (\(islandPinned.count))"))
                        .tag(AppManagerTab.island)
                    Text(L10n.t("快捷圆环（极高频 · \(ringPinned.count)）", "Loop Ring (\(ringPinned.count))"))
                        .tag(AppManagerTab.ring)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(L10n.t("搜索本机已安装应用…", "Search installed apps…"), text: $searchText)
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
                        pickAppManually(for: windowState.selectedTab)
                    } label: {
                        Label(L10n.t("浏览…", "Browse…"), systemImage: "folder")
                    }
                    .controlSize(.regular)
                }
            }
            .padding(14)

            Divider()

            // Main layered list
            if windowState.selectedTab == .island {
                islandTabList(islandPinned: islandPinned)
            } else {
                ringTabList(ringPinned: ringPinned, islandPinned: islandPinned)
            }

            Divider()

            // Footer summary
            HStack {
                Text(L10n.t(
                    "灵动岛常驻 \(islandPinned.count) 个 · 圆环极高频 \(ringPinned.count) 个（临时打开的应用自动显示在岛右侧）",
                    "\(islandPinned.count) Island pinned · \(ringPinned.count) Ring favorites (live apps auto-appear on Island)"
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if showsDoneButton {
                    Button(L10n.t("完成", "Done")) {
                        onClose()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
        .onAppear {
            allInstalledApps = coordinator.discovery.scanAllInstalledApps()
        }
    }

    // MARK: - Tab 1: Dynamic Island (Dock Pinned)

    @ViewBuilder
    private func islandTabList(islandPinned: [StageAppItem]) -> some View {
        let islandIDs = Set(islandPinned.map(\.bundleIdentifier))
        let candidates = filteredInstalledApps.filter { !islandIDs.contains($0.bundleIdentifier) }

        List {
            Section {
                if islandPinned.isEmpty {
                    emptySectionRow(
                        text: L10n.t(
                            "暂无灵动岛常驻应用，从下方选择常用 App 固定到岛左侧。",
                            "No Island-pinned apps yet. Add everyday apps from below."
                        )
                    )
                } else {
                    ForEach(islandPinned, id: \.bundleIdentifier) { item in
                        islandPinnedRow(item: item)
                    }
                    .onMove { source, destination in
                        coordinator.moveIslandPinnedApps(fromOffsets: source, toOffset: destination)
                    }
                }
            } header: {
                HStack {
                    Text(L10n.t("已固定到灵动岛（拖拽可调序）", "Pinned to Dynamic Island (Drag to Reorder)"))
                    Spacer()
                    Text(L10n.t("独立于圆环顺序", "Independent of Ring order"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Section {
                ForEach(candidates, id: \.bundleIdentifier) { item in
                    candidateRow(
                        item: item,
                        buttonTitle: L10n.t("固定到岛", "Pin to Island"),
                        prominent: false
                    ) {
                        coordinator.addApp(item, pinInIsland: true, pinInRing: false)
                    }
                }
            } header: {
                Text(L10n.t("添加应用到灵动岛", "Add Apps to Dynamic Island"))
            }
        }
        .listStyle(.inset)
    }

    private func islandPinnedRow(item: StageAppItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)

            Image(nsImage: coordinator.discovery.icon(for: item))
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(item.bundleIdentifier)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            layerTogglePill(
                title: L10n.t("上环", "Ring"),
                systemImage: "circle.circle",
                isActive: item.pinInRing,
                help: item.pinInRing
                    ? L10n.t("移出圆环高频（保留在灵动岛）", "Remove from Loop Ring (keep on Island)")
                    : L10n.t("同时加入快捷圆环极高频", "Also pin to Loop Ring")
            ) {
                coordinator.setPinState(for: item, inRing: !item.pinInRing)
            }

            removeActionButton(help: L10n.t("从灵动岛取消固定", "Unpin from Dynamic Island")) {
                coordinator.setPinState(for: item, inIsland: false)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Tab 2: Loop Ring (Ultra-High Frequency)

    @ViewBuilder
    private func ringTabList(ringPinned: [StageAppItem], islandPinned: [StageAppItem]) -> some View {
        let ringIDs = Set(ringPinned.map(\.bundleIdentifier))
        let islandPromoteCandidates = islandPinned.filter { item in
            guard !item.pinInRing else { return false }
            if trimmedQuery.isEmpty { return true }
            return item.displayName.localizedCaseInsensitiveContains(trimmedQuery)
                || item.bundleIdentifier.localizedCaseInsensitiveContains(trimmedQuery)
        }
        let promoteIDs = Set(islandPromoteCandidates.map(\.bundleIdentifier))
        let otherCandidates = filteredInstalledApps.filter {
            !ringIDs.contains($0.bundleIdentifier) && !promoteIDs.contains($0.bundleIdentifier)
        }

        List {
            Section {
                if ringPinned.isEmpty {
                    emptySectionRow(
                        text: L10n.t(
                            "暂无圆环极高频应用，推荐先从下方「灵动岛常驻」一键上环。",
                            "No Ring favorites yet. Promote Island apps below or search all apps."
                        )
                    )
                } else {
                    ForEach(Array(ringPinned.enumerated()), id: \.element.bundleIdentifier) { idx, item in
                        ringPinnedRow(
                            item: item,
                            clockLabel: StageSettings.clockPositionLabel(index: idx, total: ringPinned.count)
                        )
                    }
                    .onMove { source, destination in
                        coordinator.moveRingPinnedApps(fromOffsets: source, toOffset: destination)
                    }
                }
            } header: {
                HStack {
                    Text(L10n.t("圆环极高频（拖拽调 12 点顺时针方位）", "Loop Ring Favorites (Drag for Clock Order)"))
                    Spacer()
                    if ringPinned.count > 8 {
                        Text(L10n.t("建议 4–8 个，盲操最准", "4–8 ideal for blind flicks"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if !islandPromoteCandidates.isEmpty {
                Section {
                    ForEach(islandPromoteCandidates, id: \.bundleIdentifier) { item in
                        candidateRow(
                            item: item,
                            buttonTitle: L10n.t("加入圆环", "Add to Ring"),
                            prominent: true
                        ) {
                            coordinator.setPinState(for: item, inRing: true)
                        }
                    }
                } header: {
                    Text(L10n.t("来自灵动岛常驻 · 一键上环", "From Island Pinned · Quick Add"))
                }
            }

            Section {
                ForEach(otherCandidates, id: \.bundleIdentifier) { item in
                    candidateRow(
                        item: item,
                        buttonTitle: L10n.t("加入圆环", "Add to Ring"),
                        prominent: false
                    ) {
                        coordinator.addApp(item, pinInIsland: false, pinInRing: true)
                    }
                }
            } header: {
                Text(
                    islandPromoteCandidates.isEmpty
                        ? L10n.t("添加其他应用到圆环", "Add Apps to Loop Ring")
                        : L10n.t("其他本机应用", "Other Installed Apps")
                )
            }
        }
        .listStyle(.inset)
    }

    private func ringPinnedRow(item: StageAppItem, clockLabel: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)

            Text(clockLabel)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, alignment: .center)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                )

            Image(nsImage: coordinator.discovery.icon(for: item))
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(item.bundleIdentifier)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            layerTogglePill(
                title: L10n.t("也在岛", "Island"),
                systemImage: "dock.rectangle",
                isActive: item.pinInIsland,
                help: item.pinInIsland
                    ? L10n.t("同时常驻在灵动岛（点击可取消上岛）", "Also pinned to Island (click to unpin from Island)")
                    : L10n.t("目前仅在圆环，点击同时固定到灵动岛", "Ring-only right now; click to also pin to Island")
            ) {
                coordinator.setPinState(for: item, inIsland: !item.pinInIsland)
            }

            removeActionButton(help: L10n.t("移出圆环极高频", "Remove from Loop Ring")) {
                coordinator.setPinState(for: item, inRing: false)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Shared Row Components

    private func emptySectionRow(text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }

    private func candidateRow(
        item: StageAppItem,
        buttonTitle: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: coordinator.discovery.icon(for: item))
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(item.bundleIdentifier)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if prominent {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            } else {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func layerTogglePill(
        title: String,
        systemImage: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isActive ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.14), lineWidth: 0.75)
            )
            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func removeActionButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func pickAppManually(for tab: AppManagerTab) {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要添加到 iRing 的应用", "Choose Apps to Add to iRing")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK {
            for url in panel.urls {
                if let item = coordinator.discovery.appItem(from: url) {
                    switch tab {
                    case .island:
                        coordinator.addApp(item, pinInIsland: true, pinInRing: false)
                    case .ring:
                        coordinator.addApp(item, pinInIsland: false, pinInRing: true)
                    }
                }
            }
        }
    }
}
