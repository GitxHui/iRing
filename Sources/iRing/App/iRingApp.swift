import iRingCore
import AppKit
import Foundation

@main
@MainActor
final class iRingAppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: StageCoordinator!
    private var dockController: DockPanelController!
    private var cursorIslandController: CursorIslandController!
    private var loopRadialController: LoopRadialController!
    private var windowDragSnapController: WindowDragSnapController!
    private var menuBarController: MenuBarController!

    private static var retainedDelegate: iRingAppDelegate?

    static func main() {
        let app = NSApplication.shared
        // Accessory app: keeps the Dynamic Island non-activating (zero focus steal on switch)
        app.setActivationPolicy(.accessory)
        let delegate = iRingAppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSLog("[iRing] Another instance is already running; bringing existing instance forward.")
                others.first?.activate(options: [])
                NSApp.terminate(nil)
                return
            }
        }

        coordinator = StageCoordinator()
        NSApp.appearance = coordinator.settings.appearanceMode.nsAppearance
        coordinator.onAppearanceDidChange = { mode in
            NSApp.appearance = mode.nsAppearance
        }
        dockController = DockPanelController(coordinator: coordinator)
        cursorIslandController = CursorIslandController(
            coordinator: coordinator,
            onOpenAddApp: { [weak self] in
                self?.dockController.showAddAppWindow(initialTab: .island)
            },
            onOpenSettings: { [weak self] in
                self?.dockController.showSettingsWindow()
            }
        )
        coordinator.onCursorIslandSummonRequested = { [weak self] holdModifier in
            self?.cursorIslandController.toggleOrSummon(holdModifier: holdModifier)
        }
        coordinator.onCursorIslandDismissRequested = { [weak self] in
            self?.cursorIslandController.dismiss(animated: true, committed: false)
        }
        coordinator.onCursorIslandKeyEvent = { [weak self] keyCode, flags in
            self?.cursorIslandController.handleKeyEvent(keyCode: keyCode, flags: flags) ?? false
        }
        coordinator.onCursorIslandScrollEvent = { [weak self] dx, dy, precise, isInverted, isMomentum, isBegan, flags in
            self?.cursorIslandController.handleGlobalScrollEvent(
                rawDeltaX: dx,
                rawDeltaY: dy,
                precise: precise,
                isDirectionInverted: isInverted,
                isMomentum: isMomentum,
                isBegan: isBegan,
                flags: flags
            ) ?? false
        }
        coordinator.onOnboardingCursorIslandShowcaseChanged = { [weak self] active in
            self?.cursorIslandController.setOnboardingCursorIslandShowcase(active: active)
        }
        loopRadialController = LoopRadialController(coordinator: coordinator)
        windowDragSnapController = WindowDragSnapController(coordinator: coordinator)
        coordinator.onOnboardingTopBarShowcaseChanged = { [weak self] active in
            self?.windowDragSnapController.setOnboardingTopBarShowcase(active: active)
        }
        coordinator.onOpenAppRingForFillFrame = { [weak self] frameQuartz, screenID, anchorAppKit, excludingBundleID in
            self?.loopRadialController.openAppRingToFill(
                frameQuartz: frameQuartz,
                screenID: screenID,
                anchorAppKit: anchorAppKit,
                excludingBundleID: excludingBundleID
            )
        }
        coordinator.onRadialCancelPendingSession = { [weak self] in
            self?.loopRadialController.cancelSessionIfNeeded()
        }
        coordinator.onAccessibilityTrustChanged = { [weak self] trusted in
            if trusted {
                self?.loopRadialController.refreshEventTapIfTrusted()
                self?.windowDragSnapController.refreshEventTapIfTrusted()
            } else {
                self?.loopRadialController.stopInputMonitoring()
                self?.windowDragSnapController.stopInputMonitoring()
                self?.cursorIslandController.dismiss(animated: false)
            }
        }
        coordinator.onUpdateCheckFeedback = { [weak self] icon, text in
            guard let self else { return }
            FloatingCalloutToastController.shared.show(
                icon: icon,
                text: text,
                appearanceMode: self.coordinator.settings.appearanceMode,
                theme: self.coordinator.settings.dynamicIslandTheme,
                glassOpacity: self.coordinator.settings.clampedGlassOpacity
            )
        }
        menuBarController = MenuBarController(coordinator: coordinator, dockController: dockController)
        coordinator.start()
        if CommandLine.arguments.contains("--show-onboarding") {
            dockController.showOnboardingWindow(force: true)
        } else {
            dockController.showOnboardingWindowIfNeeded()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.summonStageGroup()
        if coordinator?.settings.hideMenuBarIcon == true || coordinator?.settings.dockShape == .radialOnly {
            dockController?.showSettingsWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        loopRadialController?.stopInputMonitoring()
        windowDragSnapController?.stopInputMonitoring()
        coordinator?.cancelActiveWindowAnimations()
        coordinator?.saveImmediately()
    }
}
