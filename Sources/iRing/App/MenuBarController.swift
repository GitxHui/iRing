import iRingCore
import AppKit
import Foundation

@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let coordinator: StageCoordinator
    private let dockController: DockPanelController
    private let menu = NSMenu()

    public init(coordinator: StageCoordinator, dockController: DockPanelController) {
        self.coordinator = coordinator
        self.dockController = dockController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            let img = Self.makeMenuBarLogoImage()
            button.image = img
        }

        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = !coordinator.settings.hideMenuBarIcon
        coordinator.onMenuBarVisibilityShouldChange = { [weak self] visible in
            self?.statusItem.isVisible = visible
        }
        coordinator.onExcludedAppPauseStateChanged = { [weak self] _ in
            self?.updateStatusButtonAppearance()
        }
        updateStatusButtonAppearance()
    }

    private func updateStatusButtonAppearance() {
        guard let button = statusItem.button else { return }
        if coordinator.isAutoPausedForExcludedApp, let front = coordinator.currentFrontmostExternalApp {
            button.appearsDisabled = true
            button.toolTip = L10n.t("iRing — 当前应用已停用（\(front.name)）", "iRing — Disabled in \(front.name)")
        } else {
            button.appearsDisabled = false
            button.toolTip = L10n.t("iRing — 快捷圆环与光标 Dock", "iRing — Loop & Cursor Dock")
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        updateStatusButtonAppearance()

        // 1. Core Island & Screen Controls
        if coordinator.settings.cursorIslandEnabled {
            let baseCursorTitle = L10n.t("打开光标 Dock", "Open Cursor Dock")
            let cursorTitle = coordinator.settings.effectiveCursorIslandShortcut
                .map { "\(baseCursorTitle)  (\($0.displayString))" }
                ?? baseCursorTitle
            let cursorItem = NSMenuItem(
                title: cursorTitle,
                action: #selector(handleSummonCursorIsland),
                keyEquivalent: ""
            )
            cursorItem.target = self
            menu.addItem(cursorItem)
        }

        if coordinator.settings.dockShape == .dynamicIsland {
            let toggleBase = coordinator.isStageHidden
                ? L10n.t("显示边缘 Dock", "Show Edge Dock")
                : L10n.t("隐藏边缘 Dock", "Hide Edge Dock")
            let toggleTitle = coordinator.settings.effectiveToggleShortcut.map { "\(toggleBase)  (\($0.displayString))" } ?? toggleBase
            let toggleItem = NSMenuItem(
                title: toggleTitle,
                action: #selector(handleToggleStage),
                keyEquivalent: ""
            )
            toggleItem.target = self
            menu.addItem(toggleItem)

            let pinItem = NSMenuItem(
                title: L10n.t("固定展开边缘 Dock", "Keep Edge Dock Expanded"),
                action: #selector(handleTogglePinned),
                keyEquivalent: ""
            )
            pinItem.target = self
            pinItem.state = coordinator.settings.dynamicIslandPinned ? .on : .off
            menu.addItem(pinItem)
        } else {
            let showEdgeItem = NSMenuItem(
                title: L10n.t("显示边缘 Dock", "Show Edge Dock"),
                action: #selector(handleEnableEdgeIsland),
                keyEquivalent: ""
            )
            showEdgeItem.target = self
            menu.addItem(showEdgeItem)
        }

        if NSScreen.screens.count > 1 && coordinator.settings.dockShape == .dynamicIsland {
            let title = L10n.t("移到下一块显示器", "Move to Next Display")
            let moveScreen = NSMenuItem(
                title: coordinator.settings.effectiveMoveScreenShortcut.map { "\(title)  (\($0.displayString))" } ?? title,
                action: #selector(handleMoveNextScreen),
                keyEquivalent: ""
            )
            moveScreen.target = self
            menu.addItem(moveScreen)
        }

        if coordinator.layoutMode == .split2 {
            let exitSplit = NSMenuItem(
                title: L10n.t("退出分屏", "Exit Split View"),
                action: #selector(handleExitSplit),
                keyEquivalent: ""
            )
            exitSplit.target = self
            menu.addItem(exitSplit)
        }

        menu.addItem(.separator())

        // 2. Core App Management & Settings
        let addItem = NSMenuItem(title: L10n.t("管理应用…", "Manage Apps…"), action: #selector(handleAddApp), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        let muteItem = NSMenuItem(title: L10n.t("静音", "Mute"), action: #selector(handleToggleMute), keyEquivalent: "")
        muteItem.target = self
        muteItem.state = coordinator.settings.isMuted ? .on : .off
        menu.addItem(muteItem)

        let prefsItem = NSMenuItem(title: L10n.t("设置…", "Settings…"), action: #selector(handleSettings), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let guideItem = NSMenuItem(title: L10n.t("入门引导…", "Walkthrough…"), action: #selector(handleReplayOnboarding), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)

        if let update = coordinator.availableUpdate {
            let updateItem = NSMenuItem(
                title: L10n.t("发现新版本 v\(update.displayVersion)…", "Update Available: v\(update.displayVersion)…"),
                action: #selector(handleOpenUpdateDownload),
                keyEquivalent: ""
            )
            updateItem.target = self
            updateItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(updateItem)
        } else {
            let checkItem = NSMenuItem(
                title: L10n.t("检查更新…", "Check for Updates…"),
                action: #selector(handleCheckForUpdates),
                keyEquivalent: ""
            )
            checkItem.target = self
            checkItem.isEnabled = !coordinator.isCheckingForUpdates
            menu.addItem(checkItem)
        }

        if !coordinator.isAccessibilityTrusted {
            menu.addItem(.separator())
            let permItem = NSMenuItem(
                title: L10n.t("开启辅助功能…", "Enable Accessibility…"),
                action: #selector(handleRequestPermission),
                keyEquivalent: ""
            )
            permItem.target = self
            permItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            menu.addItem(permItem)

            let relaunchItem = NSMenuItem(
                title: L10n.t("重启 iRing 生效", "Relaunch iRing"),
                action: #selector(handleRelaunchSelf),
                keyEquivalent: ""
            )
            relaunchItem.target = self
            relaunchItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            menu.addItem(relaunchItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.t("退出 iRing", "Quit iRing"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private static func makeMenuBarLogoImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            let px = rect.width
            let center = NSPoint(x: px * 0.50, y: px * 0.52)
            let radius = px * 0.345
            let stroke = px * 0.108

            // Crisp native monochrome template silhouette: open iRing arc + centered "i" dot & stem
            NSColor.labelColor.setStroke()
            NSColor.labelColor.setFill()

            let openRing = NSBezierPath()
            openRing.appendArc(withCenter: center, radius: radius, startAngle: 122, endAngle: 58, clockwise: false)
            openRing.lineWidth = stroke
            openRing.lineCapStyle = .round
            openRing.stroke()

            // Top 12 o'clock notch dot (slightly accented for instant recognition)
            let dotR = px * 0.068
            let dotRect = NSRect(
                x: center.x - dotR,
                y: center.y + radius - dotR,
                width: dotR * 2,
                height: dotR * 2
            )
            NSBezierPath(ovalIn: dotRect).fill()

            // Centered inner "i" pillar
            let stemW = px * 0.11
            let stemH = px * 0.24
            let stemRect = NSRect(
                x: center.x - stemW * 0.5,
                y: center.y - stemH * 0.55,
                width: stemW,
                height: stemH
            )
            NSBezierPath(roundedRect: stemRect, xRadius: stemW * 0.5, yRadius: stemW * 0.5).fill()

            return true
        }
        img.isTemplate = true
        return img
    }

    @objc private func handleSummonCursorIsland() {
        coordinator.onCursorIslandSummonRequested?(nil)
    }

    @objc private func handleToggleStage() {
        coordinator.toggleStageVisibility()
    }

    @objc private func handleEnableEdgeIsland() {
        coordinator.isStageHidden = false
        coordinator.setDockShape(.dynamicIsland)
    }

    @objc private func handleTogglePinned() {
        coordinator.toggleDynamicIslandPinned()
    }

    @objc private func handleExitSplit() {
        coordinator.exitSplitMode()
    }

    @objc private func handleMoveNextScreen() {
        coordinator.moveStageToNextScreen()
    }

    @objc private func handleAddApp() {
        dockController.showAddAppWindow(initialTab: .island)
    }

    @objc private func handleSettings() {
        dockController.showSettingsWindow()
    }

    @objc private func handleToggleMute() {
        coordinator.updateSettings { $0.isMuted.toggle() }
    }

    @objc private func handleReplayOnboarding() {
        dockController.showOnboardingWindow(force: true)
    }

    @objc private func handleCheckForUpdates() {
        coordinator.checkForUpdates(manual: true)
    }

    @objc private func handleOpenUpdateDownload() {
        coordinator.openAvailableUpdateDownload()
    }

    @objc private func handleRequestPermission() {
        coordinator.requestAccessibilityPermission()
    }

    @objc private func handleRelaunchSelf() {
        coordinator.relaunchSelf()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
