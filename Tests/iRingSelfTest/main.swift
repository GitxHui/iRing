import iRingCore
import AppKit
import CoreGraphics
import Foundation

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        passed += 1
        print("  [PASS] \(message)")
    } else {
        failed += 1
        print("  [FAIL] \(message) (\(file):\(line))")
    }
}

print("Running iRingCore Self-Tests...")

// Synthetic events only. Never post input or register a system tap in a self-test.
MainActor.assumeIsolated {
    var delivered: [CGEventType] = []
    var lastPosition = CGPoint.zero
    var resets = 0
    let relay = TapRelay(route: { type, _ in
        type == .keyDown ? .decide : .observe
    }, reset: { resets += 1 }) { type, event, _ in
        delivered.append(type)
        if type == .leftMouseDragged { lastPosition = event.location }
        return true
    }
    let paired = TapRelay(route: { type, _ in
        type == .rightMouseDown ? .consume : .observe
    }, reset: {}) { _, _, _ in false }
    let event = CGEvent(source: nil)!
    expect(paired.receive(.rightMouseDown, event) && paired.receive(.rightMouseUp, event)
           && !paired.receive(.rightMouseUp, event) && !paired.receive(.otherMouseUp, event),
           "Captured presses consume only their matching release")
    for x in 1...1000 {
        event.location = CGPoint(x: x, y: 20)
        _ = relay.receive(.leftMouseDragged, event)
    }
    _ = relay.receive(.leftMouseUp, event)
    event.location = .zero
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    expect(delivered == [.leftMouseDragged, .leftMouseUp] && lastPosition.x == 1000,
           "Pointer bursts retain the final copied position before release")

    delivered.removeAll()
    let passedThrough = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInteractive).async {
        let key = CGEvent(source: nil)!
        if !relay.receive(.keyDown, key) { passedThrough.signal() }
    }
    // Intentionally keep the main actor unavailable beyond the decision budget.
    let timely = passedThrough.wait(timeout: .now() + .milliseconds(100)) == .success
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    expect(timely && delivered.isEmpty && resets == 1,
           "Stalled UI passes the key through without replaying it after recovery")

    // With the ring open, its scrolls are taken without asking, so a busy moment cannot close it.
    var ringResets = 0, scrolls = 0
    let ring = TapRelay(route: { type, _ in type == .scrollWheel ? .consume : .observe }, reset: { ringResets += 1 }) { type, _, _ in
        if type == .scrollWheel { scrolls += 1 }
        return true
    }
    var allTaken = true
    for _ in 0..<40 { allTaken = ring.receive(.scrollWheel, event) && allTaken }
    _ = ring.receive(.mouseMoved, event)
    Thread.sleep(forTimeInterval: 0.16)
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    let kept = scrolls
    for _ in 0..<100 { allTaken = ring.receive(.scrollWheel, event) && allTaken }
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    expect(allTaken && kept == 40 && ringResets == 0, "Scrolling through a stall neither closes the ring nor leaks to the app below")

    for _ in 0..<100 { _ = relay.receive(.flagsChanged, event) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    expect(delivered.isEmpty && resets == 2, "An overloaded input queue drops stale gestures and resets once")
    _ = relay.receive(.otherMouseDown, event)
    relay.invalidate()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    expect(delivered.isEmpty, "Invalidating a tap cancels input already queued on the main actor")
}

// Simulate the permission transition without changing the Mac's privacy settings.
MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iring-trust-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let coord = StageCoordinator(persistence: PersistenceStore(directoryURL: dir))
    coord.isAccessibilityTrusted = true
    coord.setLoopEventTapActive(true)
    coord.setSnapEventTapActive(true)
    var changes: [Bool] = []
    coord.onAccessibilityTrustChanged = { changes.append($0) }
    coord.isAccessibilityTrusted = false
    coord.isAccessibilityTrusted = false
    expect(changes == [false] && coord.isGlobalInterceptionPaused,
           "Revocation pauses global input and sends a single loss notification")
    expect(!coord.isLoopEventTapActive && !coord.isSnapEventTapActive,
           "Revocation clears both event tap health flags")
    coord.setHotkeysSuspended(true)
    coord.isAccessibilityTrusted = true
    coord.isAccessibilityTrusted = true
    expect(changes == [false, true] && coord.isGlobalInterceptionPaused,
           "Regrant notifies once and preserves independent hotkey suspension")
}

// A window can disappear between the drag ending and the animation starting.
MainActor.assumeIsolated {
    let animator = WindowFrameAnimator()
    let missing = AXUIElementCreateApplication(pid_t.max)
    var results: [Bool] = []
    animator.animate(window: missing, pid: .max, runningApp: nil,
                     to: CGRect(x: 0, y: 0, width: 640, height: 480), duration: 0) {
        results.append($0)
    }
    animator.cancelAll()
    expect(results == [false], "Failed window placement finishes once without reporting success")
}

// 1. Quartz <-> AppKit round-trip on primary & negative-X secondary display
do {
    let primaryHeight: CGFloat = 1080
    let primaryQ = CGRect(x: 200, y: 80, width: 1100, height: 800)
    let primaryA = DisplayGeometry.quartzToAppKit(primaryQ, primaryHeight: primaryHeight)
    expect(primaryA == CGRect(x: 200, y: 200, width: 1100, height: 800), "Primary Quartz->AppKit conversion")
    expect(DisplayGeometry.appKitToQuartz(primaryA, primaryHeight: primaryHeight) == primaryQ, "Primary AppKit->Quartz round-trip")

    let leftQ = CGRect(x: -1500, y: 40, width: 1200, height: 900)
    let leftA = DisplayGeometry.quartzToAppKit(leftQ, primaryHeight: primaryHeight)
    expect(leftA == CGRect(x: -1500, y: 140, width: 1200, height: 900), "Secondary negative-X Quartz->AppKit conversion")
    expect(DisplayGeometry.appKitToQuartz(leftA, primaryHeight: primaryHeight) == leftQ, "Secondary negative-X round-trip")

    let scrPrimary = DisplayGeometry.ScreenInfo(
        id: "primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 2304, height: 1296),
        visibleFrameAppKit: CGRect(x: 0, y: 75, width: 2304, height: 1191),
        primaryHeight: 1296
    )
    let scrSecondary = DisplayGeometry.ScreenInfo(
        id: "secondary",
        frameAppKit: CGRect(x: -1512, y: 314, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: -1512, y: 314, width: 1512, height: 950),
        primaryHeight: 1296
    )
    let pickedPrimary = DisplayGeometry.screen(containingQuartzPoint: CGPoint(x: 600, y: 500), screens: [scrPrimary, scrSecondary])
    let pickedSecondary = DisplayGeometry.screen(containingQuartzPoint: CGPoint(x: -700, y: 200), screens: [scrPrimary, scrSecondary])
    expect(pickedPrimary?.id == "primary" && pickedSecondary?.id == "secondary", "Point-to-screen lookup resolves primary and negative-X secondary displays accurately")

    let guideSize = CGSize(width: 228, height: 216)
    let screen = scrSecondary.visibleFrameAppKit
    var settings = CGRect(x: screen.minX + 60, y: screen.minY, width: 780, height: 700)
    let right = DisplayGeometry.accessibilityGuideFrame(settings: settings, visible: screen, size: guideSize)
    expect(screen.contains(right) && right.minX > settings.maxX, "Permission guide sits right of Settings on a secondary display")
    settings.origin.x = screen.maxX - settings.width
    let left = DisplayGeometry.accessibilityGuideFrame(settings: settings, visible: screen, size: guideSize)
    expect(screen.contains(left) && left.maxX < settings.minX, "Permission guide flips left near the screen edge")
    let tight = DisplayGeometry.accessibilityGuideFrame(settings: screen, visible: screen, size: guideSize)
    expect(screen.contains(tight) && tight.maxX < screen.midX, "Full-screen Settings leaves the list exposed")

    // Loop Radial Menu Sector Math & Edge Clamping
    let anchor = CGPoint(x: 500, y: 500)
    let deadzone = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 510, y: 510), itemCount: 4)
    expect(deadzone.index == nil, "Radial center deadzone returns nil (release to cancel)")

    let topPick = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 500, y: 560), itemCount: 4)
    let rightPick = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 560, y: 500), itemCount: 4)
    let bottomPick = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 500, y: 440), itemCount: 4)
    let leftPick = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 440, y: 500), itemCount: 4)
    expect(topPick.index == 0 && rightPick.index == 1 && bottomPick.index == 2 && leftPick.index == 3, "Radial 4-sector angles resolve top/right/bottom/left clockwise")

    let wrapPick = DisplayGeometry.radialSelectedIndex(from: anchor, to: CGPoint(x: 472, y: 552), itemCount: 7)
    expect(wrapPick.index == 6, "Radial 7-item upper-left wrap-around resolves final sector")

    let clampedPrimary = DisplayGeometry.radialPanelRectAppKit(centeredAt: CGPoint(x: 10, y: 80), panelSize: 300, screens: [scrPrimary, scrSecondary])
    expect(clampedPrimary.minX >= scrPrimary.visibleFrameAppKit.minX + 8 && clampedPrimary.minY >= scrPrimary.visibleFrameAppKit.minY + 8, "Radial panel clamps cleanly inside primary screen edges")

    let clampedSecondary = DisplayGeometry.radialPanelRectAppKit(centeredAt: CGPoint(x: -1505, y: 1280), panelSize: 300, screens: [scrPrimary, scrSecondary])
    expect(clampedSecondary.minX >= scrSecondary.visibleFrameAppKit.minX + 8 && clampedSecondary.maxY <= scrSecondary.visibleFrameAppKit.maxY - 8, "Radial panel clamps cleanly inside negative-X secondary edges")

    // Loop-style position preview layouts
    let baseStage = CGRect(x: 100, y: 60, width: 1600, height: 1000)
    let leftL = DisplayGeometry.radialLayoutFrameQuartz(.leftHalf, base: baseStage, screen: scrPrimary, splitGap: 8)
    let rightL = DisplayGeometry.radialLayoutFrameQuartz(.rightHalf, base: baseStage, screen: scrPrimary, splitGap: 8)
    expect(leftL.minX == baseStage.minX && rightL.maxX == baseStage.maxX && rightL.minX - leftL.maxX == 8, "Loop preview left/right halves split the stage with exact gap")
    let maxL = DisplayGeometry.radialLayoutFrameQuartz(.maximize, base: baseStage, screen: scrPrimary, splitGap: 8)
    expect(maxL == scrPrimary.visibleFrameQuartz.integral, "Loop preview maximize fills the visible screen")
    let centerL = DisplayGeometry.radialLayoutFrameQuartz(.center, base: baseStage, screen: scrPrimary, splitGap: 8)
    expect(baseStage.contains(centerL) && abs(centerL.midX - baseStage.midX) <= 1, "Loop preview center layout stays centered inside the stage")
    expect(RadialLayoutTarget.stage.advanced(by: -1) == .center && RadialLayoutTarget.center.advanced(by: 1) == .stage, "Loop layout targets cycle with wrap-around")
}

// 2. Dynamic Island & Loop Radial Stage math on primary & negative-X secondary monitors
do {
    let secondary = DisplayGeometry.ScreenInfo(
        id: "left",
        frameAppKit: CGRect(x: -1512, y: 314, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: -1512, y: 314, width: 1512, height: 950),
        primaryHeight: 1080
    )
    var settings = StageSettings()
    settings.dockGap = 10
    settings.outerMargin = 8

    // Dynamic Island Mode: notched built-in display & non-notched external display
    let notchedScreen = DisplayGeometry.ScreenInfo(
        id: "builtin",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
        primaryHeight: 982,
        safeAreaTop: 32,
        notchWidth: 185
    )
    var islandSettings = settings
    islandSettings.dockShape = .dynamicIsland
    islandSettings.iconSize = 44
    islandSettings.magnificationScale = 1.42

    let (collapsedNotch, notchStage) = DisplayGeometry.dynamicIslandFramesQuartz(
        on: notchedScreen,
        settings: islandSettings,
        expanded: false,
        desiredExpandedWidth: 420
    )
    expect(collapsedNotch.minY == notchedScreen.frameQuartz.minY, "Collapsed Dynamic Island flush with top notch edge")
    expect(collapsedNotch.width >= 185 + 110, "Collapsed Dynamic Island wings clear physical 185pt camera notch cleanly")
    expect(abs(collapsedNotch.midX - notchedScreen.frameQuartz.midX) <= 1, "Collapsed Dynamic Island centered horizontally")
    expect(notchStage.width == notchedScreen.visibleFrameQuartz.width - 16, "Dynamic Island leaves 100% stage width untouched")

    let (expandedNotch, _) = DisplayGeometry.dynamicIslandFramesQuartz(
        on: notchedScreen,
        settings: islandSettings,
        expanded: true,
        desiredExpandedWidth: 440
    )
    expect(expandedNotch.width >= 185 + 230 && expandedNotch.height > 32 + 44 + 24, "Expanded notched Dynamic Island clears camera notch in both header ears and vertical tray")

    let (expandedExternal, extStage) = DisplayGeometry.dynamicIslandFramesQuartz(
        on: secondary,
        settings: islandSettings,
        expanded: true,
        desiredExpandedWidth: 440
    )
    expect(expandedExternal.minY == secondary.frameQuartz.minY, "Expanded external Dynamic Island anchored at screen top")
    expect(expandedExternal.width == 440 && expandedExternal.height > collapsedNotch.height, "Expanded Dynamic Island opens downward for apps + magnification")
    expect(extStage.height == secondary.visibleFrameQuartz.height - 16, "Expanded Dynamic Island preserves full stage height")

    // Bottom / Left / Right Dynamic Island edge geometries
    var bottomSettings = islandSettings
    bottomSettings.islandPosition = .bottom
    let (collapsedBottom, _) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: bottomSettings, expanded: false, desiredExpandedWidth: 440)
    let (expandedBottom, bottomStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: bottomSettings, expanded: true, desiredExpandedWidth: 440)
    expect(collapsedBottom.maxY == secondary.visibleFrameQuartz.maxY && expandedBottom.maxY == secondary.visibleFrameQuartz.maxY, "Bottom Dynamic Island anchored to bottom visible edge")
    expect(DisplayGeometry.popDirection(for: expandedBottom, on: secondary, shape: .dynamicIsland, islandPosition: .bottom) == .up && bottomStage == extStage, "Bottom Dynamic Island pops upward and preserves full stage")

    var leftSettings = islandSettings
    leftSettings.islandPosition = .left
    let (collapsedLeft, _) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: leftSettings, expanded: false, desiredExpandedWidth: 440)
    let (expandedLeft, leftStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: leftSettings, expanded: true, desiredExpandedWidth: 440)
    expect(collapsedLeft.minX == secondary.visibleFrameQuartz.minX && expandedLeft.minX == secondary.visibleFrameQuartz.minX, "Left Dynamic Island anchored flush to left edge")
    expect(expandedLeft.height == 440 && expandedLeft.width > collapsedLeft.width && DisplayGeometry.popDirection(for: expandedLeft, on: secondary, shape: .dynamicIsland, islandPosition: .left) == .right && leftStage == extStage, "Left Dynamic Island expands vertically rightward and preserves full stage")

    var rightSettings = islandSettings
    rightSettings.islandPosition = .right
    let (collapsedRight, _) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: rightSettings, expanded: false, desiredExpandedWidth: 440)
    let (expandedRight, rightStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: rightSettings, expanded: true, desiredExpandedWidth: 440)
    expect(collapsedRight.maxX == secondary.visibleFrameQuartz.maxX && expandedRight.maxX == secondary.visibleFrameQuartz.maxX, "Right Dynamic Island anchored flush to right edge")
    expect(expandedRight.height == 440 && expandedRight.width > collapsedRight.width && DisplayGeometry.popDirection(for: expandedRight, on: secondary, shape: .dynamicIsland, islandPosition: .right) == .left && rightStage == extStage, "Right Dynamic Island expands vertically leftward and preserves full stage")

    // Perpendicular drawer expansion across all 4 edges
    var topPerp = islandSettings
    topPerp.islandPosition = .top
    topPerp.islandExpandAxis = .perpendicular
    let (expTopPerpNotch, _) = DisplayGeometry.dynamicIslandFramesQuartz(on: notchedScreen, settings: topPerp, expanded: true, desiredExpandedWidth: 360)
    expect(expTopPerpNotch.minY == notchedScreen.frameQuartz.minY && expTopPerpNotch.width >= 185 + 16 && expTopPerpNotch.height > expTopPerpNotch.width, "Top perpendicular Dynamic Island opens downward as a vertical column clearing the hardware notch")

    var bottomPerp = islandSettings
    bottomPerp.islandPosition = .bottom
    bottomPerp.islandExpandAxis = .perpendicular
    let (expBottomPerp, bottomPerpStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: bottomPerp, expanded: true, desiredExpandedWidth: 360)
    expect(expBottomPerp.maxY == secondary.visibleFrameQuartz.maxY && expBottomPerp.height == 360 && expBottomPerp.width < expBottomPerp.height && bottomPerpStage == extStage, "Bottom perpendicular Dynamic Island opens upward as a vertical column and preserves full stage")

    var leftPerp = islandSettings
    leftPerp.islandPosition = .left
    leftPerp.islandExpandAxis = .perpendicular
    let (expLeftPerp, leftPerpStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: leftPerp, expanded: true, desiredExpandedWidth: 380)
    expect(expLeftPerp.minX == secondary.visibleFrameQuartz.minX && expLeftPerp.width == 380 && expLeftPerp.width > expLeftPerp.height && leftPerpStage == extStage, "Left perpendicular Dynamic Island slides out horizontally and preserves full stage")

    var rightPerp = islandSettings
    rightPerp.islandPosition = .right
    rightPerp.islandExpandAxis = .perpendicular
    let (expRightPerp, rightPerpStage) = DisplayGeometry.dynamicIslandFramesQuartz(on: secondary, settings: rightPerp, expanded: true, desiredExpandedWidth: 380)
    expect(expRightPerp.maxX == secondary.visibleFrameQuartz.maxX && expRightPerp.width == 380 && expRightPerp.width > expRightPerp.height && rightPerpStage == extStage, "Right perpendicular Dynamic Island slides out horizontally and preserves full stage")

    expect(!islandSettings.isExpandedIslandVertical && !leftPerp.isExpandedIslandVertical && topPerp.isExpandedIslandVertical && leftSettings.isExpandedIslandVertical, "isExpandedIslandVertical resolves alongEdge vs perpendicular accurately")

    // Loop RadialOnly Mode: 100% full-screen reading area
    var radialOnlySettings = settings
    radialOnlySettings.dockShape = .radialOnly
    let (_, radialStage) = DisplayGeometry.dockAndStageFramesQuartz(
        on: secondary,
        customDockOriginQuartz: nil,
        settings: radialOnlySettings,
        desiredDockHeight: 300
    )
    expect(radialStage.width == secondary.visibleFrameQuartz.width - 16 && radialStage.height == secondary.visibleFrameQuartz.height - 16, "Radial-Only mode keeps 100% full-screen stage")

    // Parabolic magnification wave math
    let peak = StageSettings.magnificationFactor(distance: 0, iconSize: 44, maxScale: 1.45)
    let mid = StageSettings.magnificationFactor(distance: 45, iconSize: 44, maxScale: 1.45)
    let far = StageSettings.magnificationFactor(distance: 200, iconSize: 44, maxScale: 1.45)
    expect(abs(peak - 1.45) < 0.0001 && mid > 1.0 && mid < peak && far == 1.0, "Parabolic magnification wave peaks smoothly and decays monotonically to 1.0")
}

// 3. 50/50 split frames inside locked stage
do {
    let stage = CGRect(x: 100, y: 50, width: 1208, height: 800)
    let (left, right) = DisplayGeometry.splitFrames(forStage: stage, splitGap: 8)
    expect(left == CGRect(x: 100, y: 50, width: 600, height: 800), "Split left frame exact")
    expect(right == CGRect(x: 708, y: 50, width: 600, height: 800), "Split right frame exact")
    expect(right.minX - left.maxX == 8 && right.maxX == stage.maxX, "Split gap & right edge exact")
}

// 5. Persistence & legacy settings migration
do {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let store = PersistenceStore(directoryURL: tmpDir)
    var settings = StageSettings()
    settings.dockShape = .radialOnly
    settings.horizontalDockHeight = 62
    settings.circularDockDiameter = 210
    settings.launchAtLogin = true
    settings.hideMenuBarIcon = true
    settings.animationSpeed = .relaxed
    settings.includePadding = false
    settings.showRadialPreview = false
    settings.radialHapticsEnabled = false
    settings.useScreenWithCursor = false
    settings.moveCursorWithWindow = true
    settings.multiScreenAppPolicy = .keepOriginalScreen
    settings.radialParticleStyle = .vortexFireworks
    settings.smoothWindowTransitions = false
    settings.splitRingHotkeyEnabled = false
    settings.splitRingShortcut = CustomKeyCombo(keyCode: 13, modifiers: CustomKeyCombo.modCommand)
    settings.splitMouseTrigger = .optionRight
    settings.splitCustomMouseButton = 4
    settings.splitCustomMouseModifiers = CustomKeyCombo.modControl
    settings.ringResizeModifier = .option
    settings.customRingColorHex = "#FF4488"
    settings.ringColorDepth = 0.60
    settings.customToggleShortcut = CustomKeyCombo(keyCode: 40, modifiers: CustomKeyCombo.modCommand | CustomKeyCombo.modShift)
    settings.customMoveScreenShortcut = CustomKeyCombo(keyCode: 96, modifiers: 0)
    settings.radialKeyboardMode = .keyCombo
    settings.radialKeyboardShortcut = CustomKeyCombo(keyCode: 12, modifiers: CustomKeyCombo.modOption)
    settings.radialModifierKey = .fnKey
    settings.radialTrigger = .customMouse
    settings.radialCustomMouseButton = 4
    settings.radialCustomMouseModifiers = CustomKeyCombo.modOption
    settings.dynamicIslandTheme = .appleGlass
    settings.islandPosition = .left
    settings.islandExpandAxis = .perpendicular
    settings.glassStyle = .frosted
    settings.glassOpacity = 0.42
    settings.glassSpecularIntensity = 0.85
    settings.hasCompletedOnboarding = true
    settings.radialIconSize = 58
    settings.customDockHeight = 520
    settings.numberSwitchModifier = .command
    settings.radialStyle = .solidDial
    settings.radialTheme = .appleGlass
    settings.radialThickness = 22
    settings.radialCornerRatio = 1.0
    settings.previewBorderThickness = 6
    settings.previewCornerRadius = 18

    let config = PersistedStageConfig(
        apps: [
            StageAppItem(bundleIdentifier: "com.openai.codex", displayName: "ChatGPT", appPath: "/Applications/ChatGPT.app"),
            StageAppItem(bundleIdentifier: "com.anthropic.claudefordesktop", displayName: "Claude", appPath: "/Applications/Claude.app")
        ],
        pinnedScreenID: "main",
        customDockOriginQuartz: CodablePoint(CGPoint(x: -1350, y: 110)),
        lastActiveBundleID: "com.openai.codex",
        settings: settings
    )
    store.save(config)
    expect(store.load() == config, "PersistenceStore JSON round-trip matches")

    let legacyJSON = """
    {"dockShape": "vertical", "dockWidth": 64, "dockGap": 8, "splitGap": 8, "toggleHotkey": "option_space", "numberSwitchModifier": "option", "smartZOrder": true, "matchWindowHeight": false}
    """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(StageSettings.self, from: legacyJSON)
    expect(decoded.outerMargin == 8, "Legacy config keeps default outerMargin")
    expect(decoded.dockShape == .dynamicIsland, "Legacy vertical/horizontal/circular dockShape migrates cleanly to Dynamic Island")
    expect(decoded.dynamicIslandTheme == .obsidian && DynamicIslandTheme.allCases == [.obsidian, .appleGlass], "DynamicIslandTheme defaults to obsidian and offers appleGlass")
    expect(decoded.islandPosition == .top && DockEdgePosition.allCases == [.top, .bottom, .left, .right], "islandPosition defaults to top and supports all 4 edges")
    expect(decoded.islandExpandAxis == .alongEdge && IslandExpandAxis.allCases == [.alongEdge, .perpendicular], "islandExpandAxis defaults to alongEdge and supports alongEdge/perpendicular")
    expect(decoded.glassStyle == .clear && AppleGlassStyle.allCases == [.clear, .regular, .frosted], "AppleGlassStyle defaults to clear and offers clear/regular/frosted")
    expect(abs(decoded.glassOpacity - 0.18) < 0.001 && abs(decoded.glassSpecularIntensity - 0.65) < 0.001 && decoded.hasCompletedOnboarding == false, "Legacy config gets native glass defaults and hasCompletedOnboarding=false")
    expect(decoded.radialIconSize == 46, "Legacy config gets default radialIconSize (46pt)")

    let legacyLayoutData = "\"card_grid\"".data(using: .utf8)!
    let migratedLayout = try JSONDecoder().decode(StageLayoutMode.self, from: legacyLayoutData)
    expect(StageLayoutMode.allCases == [.monocleStack, .split2] && migratedLayout == .monocleStack, "StageLayoutMode keeps only monocleStack & split2 and migrates legacy card_grid")

    let freshDefaults = StageSettings()
    expect(freshDefaults.dockShape == .radialOnly, "Default dockShape is Radial-Only (Edge Dock off by default)")
    expect(freshDefaults.followActiveScreen == false, "Default followActiveScreen is false (explicit drag to move Dock across screens)")
    expect(freshDefaults.radialTrigger == .middleClickDrag, "Default radialTrigger is middleClickDrag")
    expect(freshDefaults.radialRingDiameter == 300 && freshDefaults.radialIconSize == 46 && freshDefaults.radialThickness == 32 && freshDefaults.radialParticleEffects == true, "Upgraded 300pt/46pt/32pt radial ring, logo size & particle defaults")
    expect(freshDefaults.radialStyle == .classicTahoe && LoopRadialStyle.allCases.count == 3, "3 curated Loop radial styles available with classicTahoe default")
    expect(freshDefaults.radialTheme == .ocean && LoopAccentTheme.allCases.count == 9 && LoopAccentTheme.allCases.contains(.adaptiveApp) && LoopAccentTheme.allCases.contains(.appleGlass) && LoopAccentTheme.allCases.contains(.custom), "9 ring color themes available including adaptiveApp, appleGlass and custom with ocean default")
    expect(LoopRadialStyle.allCases.allSatisfy { $0.defaultCornerRatio == 1.0 }, "All curated Loop radial styles default to full circular corner ratio")
    let legacyRadialStyles = try ["\"squircle\"", "\"apple_glow\"", "\"aurora\""].map {
        try JSONDecoder().decode(LoopRadialStyle.self, from: Data($0.utf8))
    }
    expect(legacyRadialStyles.allSatisfy { $0 == .classicTahoe }, "Legacy radial styles squircle, apple_glow, and aurora decode to classicTahoe")
    expect(freshDefaults.numberSwitchModifier == .disabled, "Default numberSwitchModifier is disabled (no accidental global Cmd+1..9 hijacking)")
    expect(freshDefaults.scrollWheelSwitchesApp == false, "Default scrollWheelSwitchesApp is false")
    expect(freshDefaults.autoScaleIndicator == true && freshDefaults.magnificationScale > 1.0, "Default adaptive indicator & magnification enabled")

    let legacyFollowDecoded = try JSONDecoder().decode(StageSettings.self, from: legacyJSON)
    expect(legacyFollowDecoded.followActiveScreen == false && legacyFollowDecoded.radialTrigger == .middleClickDrag, "Legacy config defaults followActiveScreen=false & radialTrigger=middleClickDrag")
    expect(legacyFollowDecoded.radialStyle == .classicTahoe && legacyFollowDecoded.radialTheme == .ocean && legacyFollowDecoded.previewBorderThickness == 5.5, "Legacy config gets Loop style & preview defaults")

    var smallIcons = StageSettings()
    smallIcons.iconSize = 28
    var largeIcons = StageSettings()
    largeIcons.iconSize = 64
    expect(smallIcons.effectiveIndicatorSize < largeIcons.effectiveIndicatorSize, "Adaptive indicator dot scales proportionally with iconSize")
    expect(smallIcons.effectiveDockThickness < largeIcons.effectiveDockThickness, "Dock thickness scales proportionally with iconSize")

    let minimalJSON = """
    {"dockWidth": 66}
    """.data(using: .utf8)!
    let minimalDecoded = try JSONDecoder().decode(StageSettings.self, from: minimalJSON)
    expect(minimalDecoded.numberSwitchModifier == .disabled && minimalDecoded.scrollWheelSwitchesApp == false, "Minimal JSON gets safe disabled numberSwitchModifier & scrollWheelSwitchesApp defaults")

    // Loop-inspired Behavior settings: defaults, speed ordering, includePadding & legacy decode
    expect(AnimationSpeedPreset.allCases == [.instant, .fast, .smooth, .relaxed], "AnimationSpeedPreset retains legacy persisted values")
    expect(AnimationSpeedPreset.instant.isInstant && AnimationSpeedPreset.from(sliderIndex: 2) == .smooth, "AnimationSpeedPreset sliderIndex & isInstant map cleanly")
    expect(
        AnimationSpeedPreset.instant.dockFrameDuration < AnimationSpeedPreset.fast.dockFrameDuration
            && AnimationSpeedPreset.fast.dockFrameDuration < AnimationSpeedPreset.smooth.dockFrameDuration
            && AnimationSpeedPreset.smooth.dockFrameDuration < AnimationSpeedPreset.relaxed.dockFrameDuration
            && AnimationSpeedPreset.fast.ringSpringResponse < AnimationSpeedPreset.smooth.ringSpringResponse
            && AnimationSpeedPreset.smooth.ringSpringResponse < AnimationSpeedPreset.relaxed.ringSpringResponse
            && AnimationSpeedPreset.fast.previewFrameDuration < AnimationSpeedPreset.relaxed.previewFrameDuration
            && AnimationSpeedPreset.fast.fadeOutDuration < AnimationSpeedPreset.relaxed.fadeOutDuration,
        "Animation speed timings scale monotonically from instant to relaxed"
    )
    expect(
        !freshDefaults.launchAtLogin
            && !freshDefaults.hideMenuBarIcon
            && freshDefaults.animationSpeed == .smooth
            && freshDefaults.islandAnimationSpeed == .smooth
            && freshDefaults.ringAnimationSpeed == .smooth
            && freshDefaults.includePadding
            && freshDefaults.showRadialPreview
            && freshDefaults.radialHapticsEnabled
            && freshDefaults.useScreenWithCursor
            && !freshDefaults.moveCursorWithWindow,
        "Loop-inspired behavior defaults match clean out-of-the-box UX"
    )
    expect(
        !minimalDecoded.launchAtLogin
            && !minimalDecoded.hideMenuBarIcon
            && minimalDecoded.animationSpeed == .smooth
            && minimalDecoded.includePadding
            && minimalDecoded.showRadialPreview
            && minimalDecoded.radialHapticsEnabled
            && minimalDecoded.useScreenWithCursor
            && !minimalDecoded.moveCursorWithWindow,
        "Minimal JSON cleanly migrates all Loop behavior defaults"
    )

    var noPadSettings = StageSettings()
    noPadSettings.outerMargin = 14
    noPadSettings.includePadding = true
    expect(noPadSettings.effectiveOuterMargin == 14, "effectiveOuterMargin honors outerMargin when includePadding is true")
    noPadSettings.includePadding = false
    expect(noPadSettings.effectiveOuterMargin == 0, "effectiveOuterMargin zeroes margin when includePadding is false")
    let testScr = DisplayGeometry.ScreenInfo(
        id: "pad-test",
        frameAppKit: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1440, height: 875),
        primaryHeight: 900
    )
    let (_, noPadStage) = DisplayGeometry.dynamicIslandFramesQuartz(
        on: testScr,
        settings: noPadSettings,
        expanded: false,
        desiredExpandedWidth: 380
    )
    expect(noPadStage == testScr.visibleFrameQuartz.integral, "includePadding=false expands stage edge-to-edge across visibleFrame")

    // Custom keyboard shortcuts & Loop keyboard/mouse trigger settings
    let cmdShiftK = CustomKeyCombo(keyCode: 40, modifiers: CustomKeyCombo.modCommand | CustomKeyCombo.modShift)
    let f5Key = CustomKeyCombo(keyCode: 96, modifiers: 0)
    let bareLetter = CustomKeyCombo(keyCode: 40, modifiers: 0)
    expect(
        CustomKeyCombo.optionSpace.displayString == "⌥ Space"
            && CustomKeyCombo.controlOptionRight.displayString == "⌃⌥→"
            && cmdShiftK.displayString == "⇧⌘K"
            && f5Key.displayString == "F5",
        "CustomKeyCombo formats modifier glyphs and function keys cleanly"
    )
    expect(
        CustomKeyCombo.isFunctionKey(96)
            && f5Key.isValidShortcut
            && cmdShiftK.isValidShortcut
            && !bareLetter.isValidShortcut,
        "CustomKeyCombo accepts modified keys and function keys while rejecting bare letters"
    )
    expect(
        freshDefaults.toggleHotkey == .disabled
            && freshDefaults.effectiveToggleShortcut == nil
            && freshDefaults.effectiveCursorIslandShortcut == .optionSpace
            && freshDefaults.cursorIslandEnabled
            && freshDefaults.cursorIslandSoundEffects
            && freshDefaults.effectiveMoveScreenShortcut == .controlOptionRight
            && freshDefaults.radialKeyboardMode == .modifierHold
            && freshDefaults.activeRadialKeyboardShortcut == nil
            && freshDefaults.radialKeyboardShortcut == .optionQ
            && freshDefaults.radialModifierKey == .leftOption,
        "Default effective shortcuts (Cursor Island ⌥ Space, Toggle None) and trackpad-ready leftOption modifierHold defaults resolve cleanly"
    )
    var customTrig = StageSettings()
    customTrig.customToggleShortcut = cmdShiftK
    customTrig.radialKeyboardMode = .keyCombo
    customTrig.radialTrigger = .customMouse
    customTrig.radialCustomMouseButton = 3
    customTrig.radialCustomMouseModifiers = CustomKeyCombo.modOption
    L10n.setLanguage(.zhHans)
    let zhMouseDisplay = customTrig.customMouseTriggerDisplayString
    L10n.setLanguage(.en)
    let enMouseDisplay = customTrig.customMouseTriggerDisplayString
    L10n.setLanguage(.zhHans)
    expect(
        customTrig.effectiveToggleShortcut == cmdShiftK
            && customTrig.activeRadialKeyboardShortcut == .optionQ
            && zhMouseDisplay == "⌥ + 鼠标侧键 4"
            && enMouseDisplay == "⌥ + Mouse Button 4",
        "Customized shortcut, radial key combo & mouse button display string resolve accurately in zh/en"
    )
    expect(
        minimalDecoded.customToggleShortcut == nil
            && minimalDecoded.customMoveScreenShortcut == nil
            && minimalDecoded.radialKeyboardMode == .modifierHold
            && minimalDecoded.radialKeyboardShortcut == .optionQ
            && minimalDecoded.radialModifierKey == .leftOption
            && minimalDecoded.radialCustomMouseButton == 3,
        "Legacy JSON cleanly migrates custom shortcut & trackpad trigger defaults"
    )

    // Multi-screen / switch-window behavior policy & 5 Loop particle styles
    expect(
        MultiScreenAppPolicy.allCases == [.keepOriginalScreen, .smartKeepOtherScreen, .followDockScreen]
            && freshDefaults.multiScreenAppPolicy == .keepOriginalScreen
            && minimalDecoded.multiScreenAppPolicy == .keepOriginalScreen,
        "MultiScreenAppPolicy defaults to keepOriginalScreen (non-resizing focus) and migrates minimal configs"
    )
    expect(
        DisplayGeometry.shouldPreserveExistingWindowFrame(
            policy: .smartKeepOtherScreen,
            windowScreenID: "secondary",
            dockScreenID: "primary",
            hasExplicitOverrideFrame: false,
            forceAlignToDockScreen: false
        ) == true
            && DisplayGeometry.shouldPreserveExistingWindowFrame(
                policy: .smartKeepOtherScreen,
                windowScreenID: "primary",
                dockScreenID: "primary",
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == false
            && DisplayGeometry.shouldPreserveExistingWindowFrame(
                policy: .smartKeepOtherScreen,
                windowScreenID: "secondary",
                dockScreenID: "primary",
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: true
            ) == false
            && DisplayGeometry.shouldPreserveExistingWindowFrame(
                policy: .smartKeepOtherScreen,
                windowScreenID: "secondary",
                dockScreenID: "primary",
                hasExplicitOverrideFrame: true,
                forceAlignToDockScreen: false
            ) == false
            && DisplayGeometry.shouldPreserveExistingWindowFrame(
                policy: .followDockScreen,
                windowScreenID: "secondary",
                dockScreenID: "primary",
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == false
            && DisplayGeometry.shouldPreserveExistingWindowFrame(
                policy: .keepOriginalScreen,
                windowScreenID: "primary",
                dockScreenID: "primary",
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == true,
        "shouldPreserveExistingWindowFrame enforces all 3 multi-screen policies and override flags"
    )
    expect(
        LoopParticleStyle.allCases.count == 5
            && LoopParticleStyle.vortexMagic.isVortexStyle
            && LoopParticleStyle.vortexFireworks.isVortexStyle
            && LoopParticleStyle.vortexSpark.isVortexStyle
            && !LoopParticleStyle.starlightConfetti.isVortexStyle
            && freshDefaults.effectiveParticleStyle == .starlightConfetti
            && minimalDecoded.effectiveParticleStyle == .starlightConfetti,
        "LoopParticleStyle offers off + 1 Canvas + 3 Vortex presets with starlightConfetti default"
    )
    let legacyParticleStyles = try ["\"spark_burst\"", "\"orbital_dust\"", "\"aurora_ribbon\"", "\"liquid_ripple\""].map {
        try JSONDecoder().decode(LoopParticleStyle.self, from: Data($0.utf8))
    }
    expect(
        legacyParticleStyles.allSatisfy { $0 == .starlightConfetti },
        "Legacy deleted LoopParticleStyle values decode cleanly to starlightConfetti"
    )
    let legacyGeniePopJSON = """
    {"windowPopAnimationStyle": "genie"}
    """.data(using: .utf8)!
    let legacyGenieDecoded = try JSONDecoder().decode(StageSettings.self, from: legacyGeniePopJSON)
    expect(
        legacyGenieDecoded.smoothWindowTransitions == true
            && freshDefaults.smoothWindowTransitions == true
            && minimalDecoded.smoothWindowTransitions == true
            && freshDefaults.splitRingHotkeyEnabled == false
            && minimalDecoded.splitRingHotkeyEnabled == false
            && freshDefaults.splitRingShortcut == nil
            && minimalDecoded.splitRingShortcut == nil
            && freshDefaults.activeSplitRingShortcut == nil
            && freshDefaults.effectiveSplitRingShortcut == .optionS
            && minimalDecoded.effectiveSplitRingShortcut == .optionS
            && freshDefaults.splitMouseTrigger == .disabled
            && minimalDecoded.splitMouseTrigger == .disabled
            && freshDefaults.splitKeyboardMode == .disabled
            && minimalDecoded.splitKeyboardMode == .disabled
            && freshDefaults.ringResizeModifier == .command
            && minimalDecoded.ringResizeModifier == .command
            && abs(freshDefaults.ringColorDepth - 0.85) < 0.001
            && minimalDecoded.customRingColorHex == "#0071EC",
        "Legacy windowPopAnimationStyle JSON decodes cleanly and standalone split triggers default to disabled/nil"
    )

    // DisplayGeometry.scaledFrameQuartz (Ring + Modifier + Scroll resize)
    let splitBounds = CGRect(x: 0, y: 0, width: 1512, height: 950)
    let halfL = CGRect(x: 0, y: 0, width: 752, height: 950)
    let halfR = CGRect(x: 760, y: 0, width: 752, height: 950)
    let scaledL = DisplayGeometry.scaledFrameQuartz(halfL, scale: 0.70, within: splitBounds, anchor: .leftHalf)
    let scaledR = DisplayGeometry.scaledFrameQuartz(halfR, scale: 0.70, within: splitBounds, anchor: .rightHalf)
    let scaledC = DisplayGeometry.scaledFrameQuartz(splitBounds, scale: 0.30, within: splitBounds, anchor: .center)
    expect(
        scaledL.minX == 0 && scaledL.width < halfL.width
            && scaledR.maxX == halfR.maxX && scaledR.minX > halfR.minX
            && scaledC.width >= round(splitBounds.width * 0.45) - 1,
        "DisplayGeometry.scaledFrameQuartz anchors left/right/center cleanly and clamps minimum 45% scale"
    )

    // Loop 11-layout frames (halves + 4 quarters + keep/max/center) & 8-way LoopSplitTarget compass
    let layoutBase = CGRect(x: 0, y: 30, width: 1512, height: 900)
    let layoutScreen = DisplayGeometry.ScreenInfo(
        id: "loop-test",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
        primaryHeight: 982
    )
    let lh = DisplayGeometry.radialLayoutFrameQuartz(.leftHalf, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let rh = DisplayGeometry.radialLayoutFrameQuartz(.rightHalf, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let th = DisplayGeometry.radialLayoutFrameQuartz(.topHalf, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let bh = DisplayGeometry.radialLayoutFrameQuartz(.bottomHalf, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let tlq = DisplayGeometry.radialLayoutFrameQuartz(.topLeftQuarter, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let trq = DisplayGeometry.radialLayoutFrameQuartz(.topRightQuarter, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let blq = DisplayGeometry.radialLayoutFrameQuartz(.bottomLeftQuarter, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let brq = DisplayGeometry.radialLayoutFrameQuartz(.bottomRightQuarter, base: layoutBase, screen: layoutScreen, splitGap: 8)
    let legacyThirdDecoded = (try? JSONDecoder().decode(RadialLayoutTarget.self, from: "\"left_third\"".data(using: .utf8)!)) ?? .maximize
    expect(
        RadialLayoutTarget.allCases.count == 11
            && RadialLayoutTarget.leftHalf.isSplitLayout
            && RadialLayoutTarget.topRightQuarter.isSplitLayout
            && !RadialLayoutTarget.stage.isSplitLayout
            && !RadialLayoutTarget.maximize.isSplitLayout
            && RadialLayoutTarget.topHalf.cycledVariant(step: 1) == .maximize
            && RadialLayoutTarget.bottomHalf.cycledVariant(step: 1) == .center
            && RadialLayoutTarget.leftHalf.cycledVariant(step: 1) == .leftHalf
            && legacyThirdDecoded == .stage
            && lh.minX == 0 && abs((rh.minX - lh.maxX) - 8) < 1 && rh.maxX == 1512
            && abs((bh.minY - th.maxY) - 8) < 1
            && tlq.maxY == th.maxY && trq.maxX == rh.maxX && blq.minY == bh.minY && brq.minY == bh.minY,
        "Halves, 4 quarters, keep/maximize/center & cycledVariant compute cleanly without thirds"
    )

    let ringAnchor = CGPoint(x: 750, y: 500)
    let cRes = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 755, y: 502))
    let inLeft = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 680, y: 500))
    let outLeft = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 560, y: 500))
    let inRight = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 820, y: 500))
    let outRight = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 940, y: 500))
    let inTopRight = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 810, y: 560))
    let outBottom = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 750, y: 310))
    let outTop = DisplayGeometry.loopSplitTarget(from: ringAnchor, to: CGPoint(x: 750, y: 700))
    expect(
        cRes.target == .maximize && cRes.sectorIndex == nil
            && inLeft.target == .leftHalf && !inLeft.isOuterRing
            && outLeft.target == .leftHalf && !outLeft.isOuterRing
            && inRight.target == .rightHalf && !inRight.isOuterRing
            && outRight.target == .rightHalf && !outRight.isOuterRing
            && inTopRight.target == .topRightQuarter
            && outBottom.target == .bottomHalf && !outBottom.isOuterRing
            && outTop.target == .topHalf && !outTop.isOuterRing,
        "Loop 8-way compass resolves center, 4 halves, and 4 quarters cleanly at all distances"
    )

    // WindowFrameAnimator cubic ease-out interpolation
    let startRect = CGRect(x: 100, y: 200, width: 400, height: 300)
    let endRect = CGRect(x: 500, y: 200, width: 800, height: 700)
    let midRect = WindowFrameAnimator.interpolatedFrame(from: startRect, to: endRect, progress: 0.5)
    expect(
        WindowFrameAnimator.interpolatedFrame(from: startRect, to: endRect, progress: 0.0) == startRect
            && abs(midRect.origin.x - 450.0) < 0.01
            && abs(midRect.size.width - 750.0) < 0.01
            && WindowFrameAnimator.interpolatedFrame(from: startRect, to: endRect, progress: 1.0) == endRect,
        "WindowFrameAnimator.interpolatedFrame applies cubic ease-out (0.875 at t=0.5)"
    )
    let legacyNoParticlesJSON = """
    {"radialParticleEffects": false}
    """.data(using: .utf8)!
    let legacyNoParticles = try JSONDecoder().decode(StageSettings.self, from: legacyNoParticlesJSON)
    expect(
        legacyNoParticles.effectiveParticleStyle == .off,
        "Legacy radialParticleEffects=false migrates cleanly to LoopParticleStyle.off"
    )
    let legacyScaleAppear = try JSONDecoder().decode(
        AppearAnimationStyle.self,
        from: "\"scale\"".data(using: .utf8)!
    )
    let explicitFlashAppear = try JSONDecoder().decode(
        AppearAnimationStyle.self,
        from: "\"flash\"".data(using: .utf8)!
    )
    let expectedAppearCases: [AppearAnimationStyle] = [
        .roll, .mirrorFlip, .flash, .fanUnfold, .irisAperture
    ]
    let removedLiquidAppear = try JSONDecoder().decode(AppearAnimationStyle.self, from: "\"liquid_bloom\"".data(using: .utf8)!)
    let removedRadialAppear = try JSONDecoder().decode(AppearAnimationStyle.self, from: "\"radial_pop\"".data(using: .utf8)!)
    let removedClockAppear = try JSONDecoder().decode(AppearAnimationStyle.self, from: "\"clockwork_cascade\"".data(using: .utf8)!)
    let explicitNoneAppear = try JSONDecoder().decode(AppearAnimationStyle.self, from: "\"none\"".data(using: .utf8)!)
    let encodedAppear = try JSONEncoder().encode(expectedAppearCases)
    let decodedAppear = try JSONDecoder().decode([AppearAnimationStyle].self, from: encodedAppear)
    L10n.setLanguage(.zhHans)
    let allAppearHaveZhLabels = expectedAppearCases.allSatisfy { !$0.label.isEmpty && !$0.symbolName.isEmpty }
    let zhNoneAndCoinFlipMatch = AppearAnimationStyle.flash.label == "无"
        && AppearAnimationStyle.roll.label == "硬币翻转"
        && AppearAnimationStyle.mirrorFlip.label == "镜面翻转"
    L10n.setLanguage(.en)
    let allAppearHaveEnLabels = expectedAppearCases.allSatisfy { !$0.label.isEmpty }
    let enNoneAndCoinFlipMatch = AppearAnimationStyle.flash.label == "None"
        && AppearAnimationStyle.roll.label == "Coin Flip"
        && AppearAnimationStyle.mirrorFlip.label == "Mirror Flip"
    L10n.setLanguage(.zhHans)
    expect(
        ScrollWheelBehavior.browse.switchesApp(optionHeld: false) == false
            && ScrollWheelBehavior.browse.switchesApp(optionHeld: true) == true
            && ScrollWheelBehavior.switchApps.switchesApp(optionHeld: false) == true
            && ScrollWheelBehavior.switchApps.switchesApp(optionHeld: true) == false
            && ScrollWheelBehavior.browseOnly.switchesApp(optionHeld: true) == false
            && AppearAnimationStyle.allCases == expectedAppearCases
            && decodedAppear == expectedAppearCases
            && allAppearHaveZhLabels
            && allAppearHaveEnLabels
            && zhNoneAndCoinFlipMatch
            && enNoneAndCoinFlipMatch
            && legacyScaleAppear == .roll
            && removedLiquidAppear == .roll
            && removedRadialAppear == .roll
            && removedClockAppear == .roll
            && explicitNoneAppear == .flash
            && explicitFlashAppear == .flash,
        "ScrollWheelBehavior and all 5 AppearAnimationStyle animations (including Coin Flip, Mirror Flip & None) encode, decode, and localize cleanly"
    )

    // Dock badge normalization & multi-key lookup (bundleID, appPath, display/localized title)
    let badgeSnapshot = AXWindowController.DockBadgeSnapshot(
        byBundleID: ["com.tencent.xinwechat": "3"],
        byAppPath: ["/Applications/QQ.app": "12"],
        byTitleLower: ["feishu": "5"]
    )
    expect(
        AXWindowController.normalizedBadgeLabel(from: " 7 ") == "7"
            && AXWindowController.normalizedBadgeLabel(from: NSNumber(value: 18)) == "18"
            && AXWindowController.normalizedBadgeLabel(from: "•") == "•"
            && AXWindowController.normalizedBadgeLabel(from: "0") == nil
            && AXWindowController.normalizedBadgeLabel(from: NSNumber(value: 0)) == nil
            && AXWindowController.normalizedBadgeLabel(from: "  ") == nil
            && badgeSnapshot.badge(
                forBundleID: "com.tencent.xinWeChat",
                appURL: URL(fileURLWithPath: "/Applications/OtherLocation/WeChat.app"),
                displayName: "微信"
            ) == "3"
            && badgeSnapshot.badge(
                forBundleID: "com.tencent.qq",
                appURL: URL(fileURLWithPath: "/Applications/QQ.app"),
                displayName: "QQ"
            ) == "12"
            && badgeSnapshot.badge(
                forBundleID: "com.bytedance.feishu",
                appURL: URL(fileURLWithPath: "/Applications/Lark.app"),
                displayName: "Lark",
                localizedName: "Feishu"
            ) == "5",
        "DockBadgeSnapshot normalizes badge strings/numbers and matches bundleID, path, and localized names"
    )
}

// 5b. Radial app ordering & content mode filtering
do {
    let minData = "{}".data(using: .utf8)!
    let decodedSettings = try JSONDecoder().decode(StageSettings.self, from: minData)
    let decodedConfig = try JSONDecoder().decode(PersistedStageConfig.self, from: minData)
    expect(
        decodedSettings.radialAppOrderMode == .addedOrder
            && decodedSettings.radialAppContent == .pinnedAll
            && decodedConfig.ringAppOrder.isEmpty
            && decodedConfig.appUsageCounts.isEmpty
            && decodedConfig.appLastUsedTimestamps.isEmpty,
        "RadialAppOrderMode, RadialAppContentMode, and PersistedStageConfig.ringAppOrder decode with clean defaults"
    )

    let a = StageAppItem(bundleIdentifier: "com.test.a", displayName: "A", appPath: "/Applications/A.app")
    let b = StageAppItem(bundleIdentifier: "com.test.b", displayName: "B", appPath: "/Applications/B.app")
    let c = StageAppItem(bundleIdentifier: "com.test.c", displayName: "C", appPath: "/Applications/C.app")
    let items = [a, b, c]

    var cfg = PersistedStageConfig(
        apps: items,
        ringAppOrder: ["com.test.c", "com.test.a", "com.test.b"],
        settings: StageSettings(),
        appUsageCounts: ["com.test.c": 9, "com.test.a": 3],
        appLastUsedTimestamps: ["com.test.c": 200, "com.test.a": 100, "com.test.b": 300]
    )
    cfg.settings.radialAppOrderMode = .frequentFirst
    cfg.settings.radialAppContent = .pinnedRunning
    let rtData = try JSONEncoder().encode(cfg)
    let rtCfg = try JSONDecoder().decode(PersistedStageConfig.self, from: rtData)
    expect(
        rtCfg.appUsageCounts["com.test.c"] == 9
            && rtCfg.appLastUsedTimestamps["com.test.b"] == 300
            && rtCfg.ringAppOrder == ["com.test.c", "com.test.a", "com.test.b"]
            && rtCfg.settings.radialAppOrderMode == .frequentFirst
            && rtCfg.settings.radialAppContent == .pinnedRunning,
        "PersistedStageConfig ringAppOrder, usage counts & radial content settings round-trip cleanly"
    )

    let addedFixed = StageSettings.composeRadialApps(
        pinnedApps: items,
        ringAppOrder: [],
        runningRegularApps: [],
        runningBundleIDs: ["com.test.b"],
        ignoredRunningBundleIDs: [],
        contentMode: .pinnedAll,
        orderMode: .addedOrder,
        maxAppCount: 10
    )
    expect(
        addedFixed.map(\.bundleIdentifier) == ["com.test.a", "com.test.b", "com.test.c"],
        "composeRadialApps pinnedAll + addedOrder locks positions regardless of running state"
    )

    let frequentOrder = StageSettings.composeRadialApps(
        pinnedApps: items,
        ringAppOrder: [],
        runningRegularApps: [],
        runningBundleIDs: ["com.test.a"],
        ignoredRunningBundleIDs: [],
        contentMode: .pinnedAll,
        orderMode: .frequentFirst,
        maxAppCount: 10,
        usageCounts: ["com.test.c": 12, "com.test.a": 4, "com.test.b": 4],
        lastUsedTimestamps: ["com.test.a": 50, "com.test.b": 90]
    )
    expect(
        frequentOrder.map(\.bundleIdentifier) == ["com.test.c", "com.test.b", "com.test.a"],
        "composeRadialApps frequentFirst ranks highest usage first with recency tie-breaker"
    )

    let filteredRunning = StageSettings.composeRadialApps(
        pinnedApps: items,
        ringAppOrder: [],
        runningRegularApps: [],
        runningBundleIDs: ["com.test.c"],
        ignoredRunningBundleIDs: [],
        contentMode: .pinnedRunning,
        orderMode: .addedOrder,
        maxAppCount: 10
    )
    let fallbackEmptyRunning = StageSettings.composeRadialApps(
        pinnedApps: items,
        ringAppOrder: [],
        runningRegularApps: [],
        runningBundleIDs: [],
        ignoredRunningBundleIDs: [],
        contentMode: .pinnedRunning,
        orderMode: .addedOrder,
        maxAppCount: 10
    )
    expect(
        filteredRunning.map(\.bundleIdentifier) == ["com.test.c"]
            && fallbackEmptyRunning.map(\.bundleIdentifier) == ["com.test.a", "com.test.b", "com.test.c"],
        "composeRadialApps pinnedRunning hides unlaunched apps unless none are running (auto-fallback)"
    )
}

// 5c. Custom Dynamic Island width/height/padding settings & bounds clamping
do {
    let minData = "{}".data(using: .utf8)!
    let decoded = try JSONDecoder().decode(StageSettings.self, from: minData)
    expect(
        decoded.islandCustomWidth == 0
            && decoded.islandCustomHeight == 0
            && decoded.islandContentPadding == 18,
        "Dynamic Island custom width/height/padding decode with clean defaults"
    )

    let extScreen = DisplayGeometry.ScreenInfo(
        id: "ext",
        frameAppKit: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1920, height: 1055),
        primaryHeight: 1080
    )

    var s = StageSettings()
    s.islandPosition = .top
    let collapsedDefault = DisplayGeometry.dynamicIslandFramesQuartz(on: extScreen, settings: s, expanded: false, desiredExpandedWidth: 420).island
    s.islandCustomWidth = 760
    s.islandCustomHeight = 128
    let collapsedWithCustom = DisplayGeometry.dynamicIslandFramesQuartz(on: extScreen, settings: s, expanded: false, desiredExpandedWidth: 420).island
    let topCustom = DisplayGeometry.dynamicIslandFramesQuartz(on: extScreen, settings: s, expanded: true, desiredExpandedWidth: 420).island

    s.islandPosition = .left
    s.islandCustomWidth = 110
    s.islandCustomHeight = 640
    let leftCustom = DisplayGeometry.dynamicIslandFramesQuartz(on: extScreen, settings: s, expanded: true, desiredExpandedWidth: 420).island

    var tooSmall = StageSettings()
    tooSmall.islandPosition = .top
    tooSmall.iconSize = 52
    tooSmall.islandCustomHeight = 40
    let clampedTop = DisplayGeometry.dynamicIslandFramesQuartz(on: extScreen, settings: tooSmall, expanded: true, desiredExpandedWidth: 420).island
    let expectedMinTop = DisplayGeometry.minExpandedIslandDepth(
        settings: tooSmall,
        topBand: DisplayGeometry.islandHeaderInset,
        isVerticalTray: false
    )

    expect(
        collapsedDefault == collapsedWithCustom
            && topCustom.width == 760
            && topCustom.height == 128
            && leftCustom.width == 110
            && leftCustom.height == 640
            && clampedTop.height >= expectedMinTop,
        "DisplayGeometry applies custom expanded island width/height while clamping minimum safe depth"
    )
}

// 5d. Beta 2: AppLanguage localization, Dock magnification off/on, & collapsed-island number hotkeys
do {
    expect(
        AppLanguage.allCases == [.system, .zhHans, .en]
            && L10n.resolve(.system, preferredLanguages: ["zh-Hans-CN"]) == .zhHans
            && L10n.resolve(.system, preferredLanguages: ["en-US"]) == .en
            && L10n.resolve(.en, preferredLanguages: ["zh-Hans-CN"]) == .en
            && L10n.resolve(.zhHans, preferredLanguages: ["en-US"]) == .zhHans,
        "AppLanguage resolves explicit and system locales cleanly"
    )

    L10n.setLanguage(.en)
    let enDockLabel = DockShapeMode.dynamicIsland.label
    let enSplitLabel = RadialLayoutTarget.leftHalf.label
    L10n.setLanguage(.zhHans)
    let zhDockLabel = DockShapeMode.dynamicIsland.label
    let zhSplitLabel = RadialLayoutTarget.leftHalf.label
    expect(
        enDockLabel == "Edge Dock"
            && enSplitLabel == "Left Half 1/2"
            && zhDockLabel == "边缘 Dock"
            && zhSplitLabel == "左半屏 1/2",
        "L10n dynamically switches enum display labels between English and Simplified Chinese"
    )

    // NumberSwitchModifier presets, custom modifier mask, and JSON round-trip
    var numSettings = StageSettings()
    expect(
        numSettings.effectiveNumberSwitchModifiers == nil
            && numSettings.effectiveNumberSwitchSymbolPrefix == nil,
        "Default number switch hotkey is safely disabled out of the box"
    )
    numSettings.numberSwitchModifier = .command
    expect(
        numSettings.effectiveNumberSwitchModifiers == CustomKeyCombo.modCommand
            && numSettings.effectiveNumberSwitchSymbolPrefix == "⌘",
        "Explicit command number switch hotkey resolves to ⌘"
    )
    numSettings.numberSwitchModifier = .controlOption
    expect(
        numSettings.effectiveNumberSwitchModifiers == (CustomKeyCombo.modControl | CustomKeyCombo.modOption)
            && numSettings.effectiveNumberSwitchSymbolPrefix == "⌃⌥",
        "Preset controlOption number switch resolves to ⌃⌥"
    )
    numSettings.numberSwitchModifier = .custom
    numSettings.customNumberSwitchModifiers = CustomKeyCombo.modControl | CustomKeyCombo.modShift
    expect(
        numSettings.effectiveNumberSwitchModifiers == (CustomKeyCombo.modControl | CustomKeyCombo.modShift)
            && numSettings.effectiveNumberSwitchSymbolPrefix == "⌃⇧",
        "Custom number switch modifier mask resolves cleanly"
    )
    numSettings.numberSwitchModifier = .disabled
    expect(
        numSettings.effectiveNumberSwitchModifiers == nil
            && numSettings.effectiveNumberSwitchSymbolPrefix == nil,
        "Disabled number switch modifier produces nil mask and prefix"
    )

    // Round-trip language, customNumberSwitchModifiers, and Dock parameters
    var roundTripSettings = StageSettings()
    roundTripSettings.language = .en
    roundTripSettings.numberSwitchModifier = .custom
    roundTripSettings.customNumberSwitchModifiers = CustomKeyCombo.modOption | CustomKeyCombo.modCommand
    roundTripSettings.magnificationScale = 1.0
    roundTripSettings.indicatorStyle = .hidden
    roundTripSettings.animateOpeningApps = false
    roundTripSettings.islandAppSource = .pinnedOnly
    roundTripSettings.islandPosition = .bottom
    roundTripSettings.scrollWheelBehavior = .switchApps
    let encodedSettings = try JSONEncoder().encode(roundTripSettings)
    let decodedSettings = try JSONDecoder().decode(StageSettings.self, from: encodedSettings)
    expect(
        decodedSettings.language == .en
            && decodedSettings.numberSwitchModifier == .custom
            && decodedSettings.customNumberSwitchModifiers == (CustomKeyCombo.modOption | CustomKeyCombo.modCommand)
            && decodedSettings.magnificationScale == 1.0
            && decodedSettings.indicatorStyle == .hidden
            && decodedSettings.animateOpeningApps == false
            && decodedSettings.islandAppSource == .pinnedOnly
            && decodedSettings.islandPosition == .bottom
            && decodedSettings.scrollWheelBehavior == .switchApps,
        "Beta 2 StageSettings (language, customNumberSwitchModifiers, Dock controls) round-trip cleanly"
    )

    // Unified Dynamic Island pinned order never jumps on launch/quit
    let appAgy = StageAppItem(bundleIdentifier: "com.test.agy", displayName: "Antigravity", appPath: "/Applications/Antigravity.app")
    let appGpt = StageAppItem(bundleIdentifier: "com.test.gpt", displayName: "ChatGPT", appPath: "/Applications/ChatGPT.app")
    let appCode = StageAppItem(bundleIdentifier: "com.test.code", displayName: "VSCode", appPath: "/Applications/VSCode.app")
    let appClaude = StageAppItem(bundleIdentifier: "com.test.claude", displayName: "Claude", appPath: "/Applications/Claude.app")
    let stageOrder = [appGpt, appCode, appAgy, appClaude]

    let islandFixed = StageSettings.composeIslandApps(
        pinnedApps: stageOrder,
        runningRegularApps: [],
        runningBundleIDs: ["com.test.agy", "com.test.gpt", "com.test.code"],
        ignoredRunningBundleIDs: [],
        sourceMode: .pinnedAndRunning
    )
    expect(
        islandFixed.pinned.map(\.bundleIdentifier) == ["com.test.gpt", "com.test.code", "com.test.agy", "com.test.claude"]
            && islandFixed.all.map(\.bundleIdentifier) == ["com.test.gpt", "com.test.code", "com.test.agy", "com.test.claude"],
        "Dynamic Island keeps pinned apps in strictly fixed user order without hoisting running or active apps"
    )

    // Magnification Off (1.0) yields 1.0 wave factor and zero headroom
    let magOffFactor = StageSettings.magnificationFactor(distance: 0, iconSize: 44, maxScale: 1.0)
    let testScrMag = DisplayGeometry.ScreenInfo(
        id: "mag-test",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
        primaryHeight: 982
    )
    var sMagOff = StageSettings()
    sMagOff.magnificationScale = 1.0
    var sMagOn = StageSettings()
    sMagOn.magnificationScale = 1.6
    let hMagOff = DisplayGeometry.dynamicIslandFramesQuartz(on: testScrMag, settings: sMagOff, expanded: true, desiredExpandedWidth: 420).island.height
    let hMagOn = DisplayGeometry.dynamicIslandFramesQuartz(on: testScrMag, settings: sMagOn, expanded: true, desiredExpandedWidth: 420).island.height
    var sMinSize = StageSettings()
    sMinSize.iconSize = 28
    sMinSize.magnificationScale = 1.0
    let minHorizDepth = DisplayGeometry.minExpandedIslandDepth(settings: sMinSize, topBand: DisplayGeometry.islandHeaderInset, isVerticalTray: false)
    let minVertDepth = DisplayGeometry.minExpandedIslandDepth(settings: sMinSize, topBand: 0, isVerticalTray: true)
    expect(
        magOffFactor == 1.0
            && hMagOn > hMagOff
            && DisplayGeometry.magnificationOverflow(settings: sMagOff) == 0
            && DisplayGeometry.magnificationOverflow(settings: sMagOn) > 0
            && minHorizDepth <= 48
            && minVertDepth <= 50,
        "Magnification Off keeps scale 1.0 and zero overflow while minimum iconSize=28 saturates tightly"
    )

    // Trackpad left-hand modifier keys & preserving explicit legacy user choices
    expect(
        RadialModifierKey.allCases.contains(.leftOption)
            && RadialModifierKey.allCases.contains(.leftControl),
        "RadialModifierKey exposes left-hand trackpad keys (leftOption, leftControl)"
    )
    let explicitUserJSON = """
    {"numberSwitchModifier": "command", "multiScreenAppPolicy": "smart_keep_other_screen", "radialKeyboardMode": "disabled", "radialModifierKey": "left_control"}
    """.data(using: .utf8)!
    let explicitUserDecoded = try JSONDecoder().decode(StageSettings.self, from: explicitUserJSON)
    expect(
        explicitUserDecoded.numberSwitchModifier == .command
            && explicitUserDecoded.multiScreenAppPolicy == .smartKeepOtherScreen
            && explicitUserDecoded.radialKeyboardMode == .disabled
            && explicitUserDecoded.radialModifierKey == .leftControl,
        "Explicit saved user choices for number hotkeys, window policy, and triggers decode faithfully"
    )

    // RingResizeModifier off option & matching behavior
    expect(
        RingResizeModifier.allCases.contains(.disabled)
            && !RingResizeModifier.disabled.matches([.command, .option, .control, .shift])
            && RingResizeModifier.command.matches(.command),
        "RingResizeModifier supports disabling resize modifier cleanly"
    )
    let resizeDisabledJSON = """
    {"ringResizeModifier": "disabled"}
    """.data(using: .utf8)!
    let resizeDisabledDecoded = try JSONDecoder().decode(StageSettings.self, from: resizeDisabledJSON)
    expect(
        resizeDisabledDecoded.ringResizeModifier == .disabled
            && !resizeDisabledDecoded.ringScrollResizeEnabled,
        "RingResizeModifier.disabled decodes and migrates ringScrollResizeEnabled to false cleanly"
    )

    // Plain radial ring switches must not pass an override frame (preserves cross-screen & focus-only apps)
    expect(
        !DisplayGeometry.shouldPassOverrideFrameOnAppCommit(
            layout: .stage,
            pinnedFillFrame: nil,
            customWindowScale: 1.0
        )
            && DisplayGeometry.shouldPassOverrideFrameOnAppCommit(
                layout: .stage,
                pinnedFillFrame: nil,
                customWindowScale: 0.8
            )
            && DisplayGeometry.shouldPassOverrideFrameOnAppCommit(
                layout: .leftHalf,
                pinnedFillFrame: nil,
                customWindowScale: 1.0
            )
            && DisplayGeometry.shouldPassOverrideFrameOnAppCommit(
                layout: .stage,
                pinnedFillFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
                customWindowScale: 1.0
            ),
        "shouldPassOverrideFrameOnAppCommit preserves plain switches while applying resizes and splits"
    )

    // Liquid Glass clarity clamping & style derivation
    var glassTest = StageSettings()
    glassTest.glassOpacity = -0.35
    let clampedZero = glassTest.clampedGlassOpacity
    glassTest.glassOpacity = 1.4
    let clampedOne = glassTest.clampedGlassOpacity
    glassTest.glassOpacity = 0.0
    expect(
        abs(clampedZero - 0.0) < 0.001
            && abs(clampedOne - 1.0) < 0.001
            && abs(glassTest.clampedGlassOpacity - 0.0) < 0.001
            && StageSettings.derivedGlassStyle(forOpacity: 0.0) == .clear
            && StageSettings.derivedGlassStyle(forOpacity: 0.5) == .regular
            && StageSettings.derivedGlassStyle(forOpacity: 0.9) == .frosted,
        "clampedGlassOpacity clamps [0, 1] and derivedGlassStyle maps opacity cleanly"
    )

    // Symmetric top & bottom inner inset on non-notched expanded Dynamic Island
    var symDot = StageSettings()
    symDot.iconSize = 46
    symDot.indicatorStyle = .dot
    let insetDot = DisplayGeometry.horizontalIslandEdgeInset(for: symDot)
    let depthDot = DisplayGeometry.minExpandedIslandDepth(settings: symDot, topBand: DisplayGeometry.islandHeaderInset, isVerticalTray: false)
    var symHidden = symDot
    symHidden.indicatorStyle = .hidden
    let insetHidden = DisplayGeometry.horizontalIslandEdgeInset(for: symHidden)
    let depthHidden = DisplayGeometry.minExpandedIslandDepth(settings: symHidden, topBand: DisplayGeometry.islandHeaderInset, isVerticalTray: false)
    expect(
        depthDot == insetDot + (CGFloat(symDot.iconSize) + 4) + insetDot
            && depthHidden == insetHidden + (CGFloat(symHidden.iconSize) + 4) + insetHidden
            && insetDot == 9,
        "Horizontal Dynamic Island balances top and bottom insets symmetrically around icons"
    )

    // Progressive crystal-clear Liquid Glass opacity curve
    let g0 = StageSettings.glassLayerOpacities(forFrost: 0.0)
    let gLow = StageSettings.glassLayerOpacities(forFrost: 0.15)
    let gMid = StageSettings.glassLayerOpacities(forFrost: 0.55)
    let gFull = StageSettings.glassLayerOpacities(forFrost: 1.0)
    expect(
        g0.clearBlur == 0.0 && g0.regularBlur == 0.0 && g0.tintVeil == 0.0
            && gLow.clearBlur > 0.0 && gLow.clearBlur < 0.35 && gLow.regularBlur == 0.0
            && abs(gMid.clearBlur - 1.0) < 0.001
            && gFull.clearBlur == 1.0 && gFull.regularBlur == 1.0 && gFull.tintVeil == 1.0,
        "glassLayerOpacities delivers zero blur at maximum clarity and smooth ramp to full frost"
    )

    // Independent switch-window toggles: defaults, legacy migration, and 4-way WindowSwitchAction resolver
    let freshSwitchDefaults = StageSettings()
    let keepMigrated = try JSONDecoder().decode(
        StageSettings.self,
        from: #"{"multiScreenAppPolicy": "keep_original_screen"}"#.data(using: .utf8)!
    )
    let smartMigrated = try JSONDecoder().decode(
        StageSettings.self,
        from: #"{"multiScreenAppPolicy": "smart_keep_other_screen"}"#.data(using: .utf8)!
    )
    let followMigrated = try JSONDecoder().decode(
        StageSettings.self,
        from: #"{"multiScreenAppPolicy": "follow_dock_screen"}"#.data(using: .utf8)!
    )
    let explicitToggles = try JSONDecoder().decode(
        StageSettings.self,
        from: #"{"autoFitWindowOnSwitch": false, "pullCrossScreenAppsToIsland": true}"#.data(using: .utf8)!
    )
    expect(
        !freshSwitchDefaults.autoFitWindowOnSwitch
            && !freshSwitchDefaults.pullCrossScreenAppsToIsland
            && !keepMigrated.autoFitWindowOnSwitch && !keepMigrated.pullCrossScreenAppsToIsland
            && smartMigrated.autoFitWindowOnSwitch && !smartMigrated.pullCrossScreenAppsToIsland
            && followMigrated.autoFitWindowOnSwitch && followMigrated.pullCrossScreenAppsToIsland
            && !explicitToggles.autoFitWindowOnSwitch && explicitToggles.pullCrossScreenAppsToIsland,
        "Switch-window toggles default off, migrate legacy policies cleanly, and decode explicit values"
    )

    let switchMainScreen = DisplayGeometry.ScreenInfo(
        id: "main",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 38, width: 1512, height: 912),
        primaryHeight: 982,
        safeAreaTop: 32,
        notchWidth: 185
    )
    let otherWinRect = CGRect(x: -1600, y: 40, width: 700, height: 500)
    let sameWinRect = CGRect(x: 120, y: 80, width: 700, height: 500)
    do {
        let ext = DisplayGeometry.ScreenInfo(
            id: "ext",
            frameAppKit: CGRect(x: -1920, y: -98, width: 1920, height: 1080),
            visibleFrameAppKit: CGRect(x: -1920, y: -98, width: 1920, height: 1050),
            primaryHeight: 982, safeAreaTop: 0, notchWidth: 0
        )
        let screens = [switchMainScreen, ext]
        typealias Snapshot = AXWindowController.OnScreenWindowSnapshot
        let old = Snapshot(windowNumber: 10, pid: 42, layer: 0, frameQuartz: otherWinRect)
        let moved = Snapshot(windowNumber: 11, pid: 42, layer: 0, frameQuartz: sameWinRect)
        let behind = Snapshot(windowNumber: 12, pid: 42, layer: 0, frameQuartz: sameWinRect)
        let panel = Snapshot(windowNumber: 13, pid: 42, layer: 3, frameQuartz: sameWinRect)
        let another = Snapshot(windowNumber: 14, pid: 43, layer: 0, frameQuartz: sameWinRect)
        let visible = [panel, old, another, moved, behind]
        let local = AXWindowController.switchWindows(in: visible, on: switchMainScreen, screens: screens)
        expect(local[42] == moved && local[43] == another,
               "Loop and Dock prefer the invoking screen even when another display had focus")
        expect(AXWindowController.switchWindows(in: visible, on: ext, screens: screens)[42] == old,
               "Invoking on the other display chooses that display's window")
        expect(AXWindowController.switchWindows(in: [behind, moved], on: switchMainScreen, screens: screens)[42] == behind,
               "Frontmost window identity wins when two windows have identical frames")
        expect(AXWindowController.switchWindows(in: [panel, moved], on: ext, screens: screens)[42] == moved,
               "A window on another visible display wins over a floating panel")
        expect(AXWindowController.switchWindows(in: [panel, another], on: switchMainScreen, screens: screens)[42] == nil,
               "The previous Space's window is not reused when no normal window is visible")
    }
    let pullPreserveAction = DisplayGeometry.resolveWindowSwitchAction(
        autoFitWindowOnSwitch: false,
        pullCrossScreenAppsToIsland: true,
        existingFrameQuartz: otherWinRect,
        windowScreenID: "ext",
        dockScreen: switchMainScreen,
        hasExplicitOverrideFrame: false,
        forceAlignToDockScreen: false
    )
    var expectedPullPreserveWidth: CGFloat = 0
    if case .moveToScreenPreservingSize(let moved) = pullPreserveAction {
        expectedPullPreserveWidth = moved.width
    }
    expect(
        DisplayGeometry.resolveWindowSwitchAction(
            autoFitWindowOnSwitch: false,
            pullCrossScreenAppsToIsland: false,
            existingFrameQuartz: otherWinRect,
            windowScreenID: "ext",
            dockScreen: switchMainScreen,
            hasExplicitOverrideFrame: false,
            forceAlignToDockScreen: false
        ) == .preserveExisting
            && DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: true,
                pullCrossScreenAppsToIsland: false,
                existingFrameQuartz: otherWinRect,
                windowScreenID: "ext",
                dockScreen: switchMainScreen,
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == .preserveExisting
            && DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: true,
                pullCrossScreenAppsToIsland: false,
                existingFrameQuartz: sameWinRect,
                windowScreenID: "main",
                dockScreen: switchMainScreen,
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == .fitToStage
            && DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: true,
                pullCrossScreenAppsToIsland: true,
                existingFrameQuartz: otherWinRect,
                windowScreenID: "ext",
                dockScreen: switchMainScreen,
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: false
            ) == .fitToStage
            && expectedPullPreserveWidth == 700
            && DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: false,
                pullCrossScreenAppsToIsland: false,
                existingFrameQuartz: otherWinRect,
                windowScreenID: "ext",
                dockScreen: switchMainScreen,
                hasExplicitOverrideFrame: true,
                forceAlignToDockScreen: false
            ) == .fitToStage
            && DisplayGeometry.resolveWindowSwitchAction(
                autoFitWindowOnSwitch: false,
                pullCrossScreenAppsToIsland: false,
                existingFrameQuartz: otherWinRect,
                windowScreenID: "ext",
                dockScreen: switchMainScreen,
                hasExplicitOverrideFrame: false,
                forceAlignToDockScreen: true
            ) == .fitToStage,
        "resolveWindowSwitchAction enforces all 4 combinations of autoFit and pullCrossScreen toggles"
    )

    // Adaptive 3-layer Liquid Glass edge lighting metrics
    let clearRim = StageSettings.glassRimMetrics(forFrost: 0.0, isDark: false)
    let frostedRim = StageSettings.glassRimMetrics(forFrost: 1.0, isDark: false)
    expect(
        clearRim.specularPeakAlpha > clearRim.specularMidAlpha * 4.0
            && clearRim.outerContactAlpha > frostedRim.outerContactAlpha
            && frostedRim.bevelWidth > clearRim.bevelWidth
            && frostedRim.bevelBlur > clearRim.bevelBlur
            && frostedRim.specularMidAlpha > clearRim.specularMidAlpha,
        "glassRimMetrics adapts bevel thickness, corner catch-lights, and outer refractive contour with clarity"
    )

    // LaunchServices lsappinfo badge parsing + DockSnapshot merge + centered indicator gap
    let sampleLSOutput = """
    { "CFBundleIdentifier"="com.openai.codex", "LSASN"=ASN:0x0-0xd21d21:, "StatusLabel"={ "label"="1" } }
    ---
    { "CFBundleIdentifier"="com.tencent.xinWeChat", "LSASN"=ASN:0x0-0x3e03e:, "StatusLabel"={ "label"="99+" } }
    ---
    { "CFBundleIdentifier"="com.google.Chrome", "LSASN"=ASN:0x0-0xb23b23:, "StatusLabel"={ "label"="" } }
    ---
    { "CFBundleIdentifier"="com.apple.Safari", "LSASN"=ASN:0x0-0x11111:, "StatusLabel"={ "label"="0" } }
    """
    let parsedLS = AXWindowController.parseLSAppInfoBadges(from: sampleLSOutput)
    let lsSnap = AXWindowController.DockBadgeSnapshot(byBundleID: parsedLS)
    let axSnap = AXWindowController.DockBadgeSnapshot(byBundleID: ["com.anthropic.claudefordesktop": "3"])
    let mergedSnap = lsSnap.merged(with: axSnap)
    expect(
        parsedLS["com.openai.codex"] == "1"
            && parsedLS["com.tencent.xinwechat"] == "99+"
            && parsedLS["com.google.chrome"] == nil
            && parsedLS["com.apple.safari"] == nil
            && mergedSnap.badge(forBundleID: "com.openai.codex", appURL: URL(fileURLWithPath: "/Applications/ChatGPT.app"), displayName: "ChatGPT") == "1"
            && mergedSnap.badge(forBundleID: "com.anthropic.claudefordesktop", appURL: URL(fileURLWithPath: "/Applications/Claude.app"), displayName: "Claude") == "3"
            && DisplayGeometry.islandIndicatorOuterPadding > DisplayGeometry.horizontalIndicatorGap,
        "LaunchServices badge parser & snapshot merge resolve unread counts reliably and center status dots"
    )

    // Motion Presets (Vivid vs Clean Mode / 简洁模式)
    var motionPresetSettings = StageSettings()
    expect(
        motionPresetSettings.isVividMotionPreset && !motionPresetSettings.isCleanModePreset && motionPresetSettings.cursorIslandSoundEffects,
        "Default StageSettings starts in Vivid motion preset"
    )
    var mutedSettings = motionPresetSettings
    mutedSettings.isMuted = true
    let restoredMute = try? JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(mutedSettings))
    expect(restoredMute?.isMuted == true && restoredMute?.cursorIslandSoundEffects == false,
           "Mute persists through the existing sound preference")
    mutedSettings.isMuted = false
    expect(mutedSettings == motionPresetSettings, "Unmuting restores the original settings including motion and haptics")
    motionPresetSettings.applyCleanModePreset()
    expect(
        motionPresetSettings.radialParticleStyle == .off
            && !motionPresetSettings.radialParticleEffects
            && motionPresetSettings.magnificationScale == 1.0
            && !motionPresetSettings.animateOpeningApps
            && motionPresetSettings.appearAnimationStyle == .flash
            && !motionPresetSettings.smoothWindowTransitions
            && !motionPresetSettings.cursorIslandSoundEffects
            && motionPresetSettings.animationSpeed == .fast
            && motionPresetSettings.isMinimalMotionPreset
            && motionPresetSettings.isCleanModePreset
            && !motionPresetSettings.isVividMotionPreset,
        "applyCleanModePreset disables distracting effects, sound & glint and keeps snappy fast speed"
    )
    motionPresetSettings.magnificationScale = 1.3
    expect(
        !motionPresetSettings.isCleanModePreset && !motionPresetSettings.isVividMotionPreset,
        "Tweaking a single motion option after preset switches detection to custom state"
    )
    motionPresetSettings.applyVividMotionPreset()
    expect(
        motionPresetSettings.radialParticleStyle == .starlightConfetti
            && motionPresetSettings.radialParticleEffects
            && motionPresetSettings.magnificationScale == 1.42
            && motionPresetSettings.animateOpeningApps
            && motionPresetSettings.appearAnimationStyle == .roll
            && motionPresetSettings.smoothWindowTransitions
            && motionPresetSettings.cursorIslandSoundEffects
            && motionPresetSettings.animationSpeed == .smooth
            && motionPresetSettings.isVividMotionPreset
            && !motionPresetSettings.isCleanModePreset,
        "applyVividMotionPreset restores standard expressive motion & sound defaults"
    )

    // Appearance Mode (System / Light / Dark) & backward-compatible settings decoding
    var nightSettings = StageSettings()
    let defaultAppearanceCheck = nightSettings.appearanceMode == .system
        && AppAppearanceMode.system.nsAppearance == nil
        && AppAppearanceMode.light.nsAppearance != nil
        && AppAppearanceMode.dark.nsAppearance != nil
    nightSettings.appearanceMode = .dark
    let nightData = try JSONEncoder().encode(nightSettings)
    let nightDecoded = try JSONDecoder().decode(StageSettings.self, from: nightData)
    let legacyNightDecoded = try JSONDecoder().decode(
        StageSettings.self,
        from: "{\"nightAmbiance\":\"aurora_night\"}".data(using: .utf8)!
    )
    expect(
        defaultAppearanceCheck
            && nightDecoded.appearanceMode == .dark
            && legacyNightDecoded.appearanceMode == .system,
        "AppAppearanceMode maps NSAppearance cleanly, persists, and ignores legacy nightAmbiance keys"
    )

    // Strict Collapsed Dynamic Island Hit-Test (excludes outward margins and concave flare corners)
    let topIslandBg = CGRect(x: 500, y: 1044, width: 220, height: 36)
    let bottomIslandBg = CGRect(x: 500, y: 0, width: 220, height: 36)
    let leftIslandBg = CGRect(x: 0, y: 400, width: 36, height: 220)
    let rightIslandBg = CGRect(x: 1404, y: 400, width: 36, height: 220)
    let strictHitChecks =
        // Outside frame by 1pt -> must NOT trigger
        !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 610, y: 1043),
            backgroundFrameAppKit: topIslandBg,
            edge: .top
        )
        // Inside concave flare ear on left (x = 502 within [500, 509)) -> must NOT trigger
        && !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 502, y: 1060),
            backgroundFrameAppKit: topIslandBg,
            edge: .top
        )
        // Inside concave flare ear on right (x = 716 within (711, 720]) -> must NOT trigger
        && !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 716, y: 1060),
            backgroundFrameAppKit: topIslandBg,
            edge: .top
        )
        // Inside visible body -> MUST trigger across all 4 edges
        && DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 610, y: 1060),
            backgroundFrameAppKit: topIslandBg,
            edge: .top
        )
        && DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 610, y: 18),
            backgroundFrameAppKit: bottomIslandBg,
            edge: .bottom
        )
        && !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 503, y: 18),
            backgroundFrameAppKit: bottomIslandBg,
            edge: .bottom
        )
        && DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 18, y: 510),
            backgroundFrameAppKit: leftIslandBg,
            edge: .left
        )
        && !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 18, y: 403),
            backgroundFrameAppKit: leftIslandBg,
            edge: .left
        )
        && DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 1422, y: 510),
            backgroundFrameAppKit: rightIslandBg,
            edge: .right
        )
        && !DisplayGeometry.collapsedDynamicIslandContains(
            pointAppKit: CGPoint(x: 1422, y: 617),
            backgroundFrameAppKit: rightIslandBg,
            edge: .right
        )
    expect(
        strictHitChecks,
        "DisplayGeometry.collapsedDynamicIslandContains excludes outward buffer and concave flare ears across all 4 edges"
    )

    // Trackpad 1-finger slide & 2-finger continuous scroll resize scaling
    let shrunkDrag = DisplayGeometry.adjustedWindowScale(current: 1.0, pointerDeltaY: -60)
    let grownDrag = DisplayGeometry.adjustedWindowScale(current: shrunkDrag, pointerDeltaY: 30)
    let shrunkScroll = DisplayGeometry.adjustedWindowScale(current: 1.0, scrollDelta: -45, precise: true)
    let notchedStep = DisplayGeometry.adjustedWindowScale(current: 0.70, scrollDelta: 1, precise: false)
    let clampedMin = DisplayGeometry.adjustedWindowScale(current: 0.45, pointerDeltaY: -100)
    let clampedMax = DisplayGeometry.adjustedWindowScale(current: 1.0, scrollDelta: 100, precise: true)
    expect(
        abs(shrunkDrag - 0.75) < 0.001
            && abs(grownDrag - 0.875) < 0.001
            && abs(shrunkScroll - 0.75) < 0.001
            && abs(notchedStep - 0.75) < 0.001
            && clampedMin == 0.45
            && clampedMax == 1.0,
        "DisplayGeometry.adjustedWindowScale handles 1-finger drag, 2-finger trackpad scroll, and notched wheel clamping cleanly"
    )

    // Independent Dynamic Island and Loop Ring animation speeds + legacy migration
    let legacySpeedJSON = """
    {"animationSpeed": "relaxed"}
    """.data(using: .utf8)!
    let legacySpeedDecoded = try JSONDecoder().decode(StageSettings.self, from: legacySpeedJSON)
    expect(AnimationSpeedPreset.speeds == [.fast, .smooth, .relaxed], "Transition speed picker has three speeds")
    var savedFast = try JSONDecoder().decode(StageSettings.self, from: Data(#"{"animationSpeed":"fast"}"#.utf8))
    expect(savedFast.preferredAnimationSpeed == .fast, "Keep existing fast preference on upgrade")
    savedFast.setAnimationsEnabled(false)
    var restored = try JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(savedFast))
    expect(restored.animationSpeed.isInstant && restored.islandAnimationSpeed.isInstant
        && restored.ringAnimationSpeed.isInstant && restored.preferredAnimationSpeed == .fast,
        "Disabled transitions remember the previous speed across launches")
    restored.setAnimationsEnabled(true)
    expect(restored.animationSpeed == .fast && restored.ringAnimationSpeed == .fast
        && restored.islandAnimationSpeed == .fast, "Re-enabling restores the selected speed")
    let oldInstant = try JSONDecoder().decode(StageSettings.self, from: Data(#"{"animationSpeed":"instant"}"#.utf8))
    expect(oldInstant.animationSpeed.isInstant && oldInstant.preferredAnimationSpeed == .smooth,
        "Legacy instant stays off and suggests standard when enabled")
    var splitSpeedSettings = StageSettings()
    splitSpeedSettings.islandAnimationSpeed = .instant
    splitSpeedSettings.ringAnimationSpeed = .smooth
    let splitSpeedData = try JSONEncoder().encode(splitSpeedSettings)
    let splitSpeedDecoded = try JSONDecoder().decode(StageSettings.self, from: splitSpeedData)
    var customMinimal = StageSettings()
    customMinimal.applyMinimalMotionPreset()
    customMinimal.ringAnimationSpeed = .relaxed
    expect(
        legacySpeedDecoded.islandAnimationSpeed == .relaxed
            && legacySpeedDecoded.ringAnimationSpeed == .relaxed
            && splitSpeedDecoded.islandAnimationSpeed == .instant
            && splitSpeedDecoded.ringAnimationSpeed == .smooth
            && AnimationSpeedPreset.instant.springScale == 0.0
            && AnimationSpeedPreset.fast.springScale < AnimationSpeedPreset.smooth.springScale
            && AnimationSpeedPreset.smooth.springScale < AnimationSpeedPreset.relaxed.springScale
            && !customMinimal.isMinimalMotionPreset,
        "Independent islandAnimationSpeed and ringAnimationSpeed encode/decode, migrate legacy speed, and gate minimal preset accurately"
    )

    // 1-key unified Trackpad flow (Left Option only) + optional split-hold conflict resolution
    var unifiedSettings = StageSettings()
    let defaultConflicts = unifiedSettings.modifierKeyConflicts()
    unifiedSettings.splitKeyboardMode = .modifierHold
    unifiedSettings.splitModifierKey = .leftOption
    let appSplitConflicts = unifiedSettings.modifierKeyConflicts()
    unifiedSettings.resolveModifierKeyConflicts()
    unifiedSettings.ringScrollResizeEnabled = false
    let retiredOptionScrollJSON = """
    {"splitMouseTrigger": "option_scroll"}
    """.data(using: .utf8)!
    let retiredOptionScrollDecoded = try JSONDecoder().decode(StageSettings.self, from: retiredOptionScrollJSON)
    let unifiedData = try JSONEncoder().encode(unifiedSettings)
    let unifiedDecoded = try JSONDecoder().decode(StageSettings.self, from: unifiedData)
    expect(
        StageSettings().radialKeyboardMode == .modifierHold
            && StageSettings().radialModifierKey == .leftOption
            && StageSettings().splitKeyboardMode == .disabled
            && StageSettings().ringScrollResizeEnabled
            && defaultConflicts.isEmpty
            && appSplitConflicts == [.appAndSplitSameKey]
            && unifiedSettings.modifierKeyConflicts().isEmpty
            && retiredOptionScrollDecoded.splitMouseTrigger == .disabled
            && !unifiedDecoded.ringScrollResizeEnabled
            && unifiedDecoded.splitKeyboardMode == .modifierHold,
        "1-key unified control defaults cleanly, retires option_scroll, and checks app-vs-split conflicts"
    )

    // v3: Adaptive Loop ring color theme, icon color extractor, & None-by-default split triggers
    var adaptiveSettings = StageSettings()
    adaptiveSettings.radialTheme = .adaptiveApp
    let adaptiveData = try JSONEncoder().encode(adaptiveSettings)
    let adaptiveDecoded = try JSONDecoder().decode(StageSettings.self, from: adaptiveData)
    let unknownThemeDecoded = try JSONDecoder().decode(LoopAccentTheme.self, from: "\"unknown_future_theme\"".data(using: .utf8)!)
    L10n.setLanguage(.zhHans)
    let zhAdaptiveLabel = LoopAccentTheme.adaptiveApp.label
    let zhSplitNoneLabel = SplitMouseTriggerMode.disabled.label
    L10n.setLanguage(.en)
    let enAdaptiveLabel = LoopAccentTheme.adaptiveApp.label
    let enSplitNoneLabel = SplitMouseTriggerMode.disabled.label
    L10n.setLanguage(.zhHans)
    expect(
        adaptiveDecoded.radialTheme == .adaptiveApp
            && unknownThemeDecoded == .ocean
            && zhAdaptiveLabel == "跟随应用色"
            && enAdaptiveLabel == "Follow App"
            && zhSplitNoneLabel == "无"
            && enSplitNoneLabel == "None",
        "v3 adaptiveApp theme & SplitMouseTriggerMode.disabled ('None'/'无') encode, decode, and localize cleanly"
    )

    func makeSolidIcon(_ color: NSColor, size: CGFloat = 64) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }

    let redIcon = makeSolidIcon(NSColor(srgbRed: 0.92, green: 0.14, blue: 0.18, alpha: 1.0))
    let blueIcon = makeSolidIcon(NSColor(srgbRed: 0.10, green: 0.45, blue: 0.95, alpha: 1.0))
    let whiteBgGreenEmblemIcon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        NSColor(srgbRed: 0.12, green: 0.76, blue: 0.34, alpha: 1.0).setFill()
        rect.insetBy(dx: 18, dy: 18).fill()
        return true
    }
    let monochromeIcon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
        NSColor(white: 0.96, alpha: 1.0).setFill()
        rect.fill()
        NSColor(white: 0.12, alpha: 1.0).setFill()
        rect.insetBy(dx: 16, dy: 16).fill()
        return true
    }
    let emptyIcon = NSImage(size: NSSize(width: 64, height: 64))

    let redPalette = AppIconColorExtractor.extractPalette(from: redIcon)
    let greenPalette = AppIconColorExtractor.extractPalette(from: whiteBgGreenEmblemIcon)
    let monoPalette = AppIconColorExtractor.extractPalette(from: monochromeIcon)
    let emptyPalette = AppIconColorExtractor.extractPalette(from: emptyIcon)

    AppIconColorExtractor.shared.clearCache()
    let cachedFirst = AppIconColorExtractor.shared.palette(for: redIcon, cacheKey: "v3-cache-test")
    let cachedSecond = AppIconColorExtractor.shared.palette(for: blueIcon, cacheKey: "v3-cache-test")
    AppIconColorExtractor.shared.clearCache()
    let afterClear = AppIconColorExtractor.shared.palette(for: blueIcon, cacheKey: "v3-cache-test")

    expect(
        redPalette.primary.red > redPalette.primary.green && redPalette.primary.red > redPalette.primary.blue
            && redPalette.secondary.red < redPalette.primary.red
            && greenPalette.primary.green > greenPalette.primary.red && greenPalette.primary.green > greenPalette.primary.blue
            && monoPalette == AdaptiveColorPair.neutralSlate
            && emptyPalette == AdaptiveColorPair.neutralSlate
            && cachedFirst == redPalette
            && cachedSecond == cachedFirst
            && afterClear.primary.blue > afterClear.primary.red,
        "AppIconColorExtractor extracts dominant hues, ignores white backgrounds, falls back on monochrome/empty icons, and caches cleanly"
    )

    let explicitSplitJSON = """
    {"splitMouseTrigger": "option_right", "splitKeyboardMode": "key_combo", "splitRingHotkeyEnabled": true, "splitRingShortcut": {"keyCode": 1, "modifiers": 2}}
    """.data(using: .utf8)!
    let explicitSplitDecoded = try JSONDecoder().decode(StageSettings.self, from: explicitSplitJSON)
    let unknownSplitMouse = try JSONDecoder().decode(SplitMouseTriggerMode.self, from: "\"future_button\"".data(using: .utf8)!)
    expect(
        explicitSplitDecoded.splitMouseTrigger == .optionRight
            && explicitSplitDecoded.splitKeyboardMode == .keyCombo
            && explicitSplitDecoded.splitRingHotkeyEnabled == true
            && explicitSplitDecoded.activeSplitRingShortcut == .optionS
            && unknownSplitMouse == .disabled,
        "User-customized standalone split triggers decode cleanly while unknown mouse triggers default to disabled"
    )

    // v3: Dynamic Island drag-to-split zones (primary & negative-X secondary) + Plan A unpin drop zone placement
    let dragScreenPrimary = DisplayGeometry.ScreenInfo(
        id: "drag-primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
        primaryHeight: 982
    )
    let dragScreenLeft = DisplayGeometry.ScreenInfo(
        id: "drag-left",
        frameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1055),
        primaryHeight: 982
    )
    let pVis = dragScreenPrimary.visibleFrameQuartz
    let lVis = dragScreenLeft.visibleFrameQuartz

    expect(
        DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.minX + 80, y: pVis.minY + 80), on: dragScreenPrimary) == .topLeftQuarter
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.maxX - 80, y: pVis.minY + 80), on: dragScreenPrimary) == .topRightQuarter
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.minX + 80, y: pVis.maxY - 80), on: dragScreenPrimary) == .bottomLeftQuarter
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.maxX - 80, y: pVis.maxY - 80), on: dragScreenPrimary) == .bottomRightQuarter
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.minX + 180, y: pVis.midY), on: dragScreenPrimary) == .leftHalf
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.maxX - 180, y: pVis.midY), on: dragScreenPrimary) == .rightHalf
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.midX, y: pVis.minY + 60), on: dragScreenPrimary) == .topHalf
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.midX, y: pVis.maxY - 60), on: dragScreenPrimary) == .bottomHalf
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: pVis.midX, y: pVis.midY), on: dragScreenPrimary) == .maximize
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: lVis.minX + 120, y: lVis.midY), on: dragScreenLeft) == .leftHalf
            && DisplayGeometry.islandDragSplitTarget(atQuartzPoint: CGPoint(x: lVis.midX, y: lVis.midY), on: dragScreenLeft) == .maximize,
        "DisplayGeometry.islandDragSplitTarget resolves all 9 desktop split zones across primary and negative-X displays"
    )

    let topIslandAppKit = CGRect(x: 500, y: 890, width: 512, height: 60)
    let botIslandAppKit = CGRect(x: 500, y: 0, width: 512, height: 60)
    let leftIslandAppKit = CGRect(x: 0, y: 260, width: 64, height: 420)
    let rightIslandAppKit = CGRect(x: 1448, y: 260, width: 64, height: 420)

    let unpinTop = DisplayGeometry.islandUnpinZoneRectAppKit(forIslandFrameAppKit: topIslandAppKit, edge: .top, screen: dragScreenPrimary)
    let unpinBot = DisplayGeometry.islandUnpinZoneRectAppKit(forIslandFrameAppKit: botIslandAppKit, edge: .bottom, screen: dragScreenPrimary)
    let unpinLeft = DisplayGeometry.islandUnpinZoneRectAppKit(forIslandFrameAppKit: leftIslandAppKit, edge: .left, screen: dragScreenPrimary)
    let unpinRight = DisplayGeometry.islandUnpinZoneRectAppKit(forIslandFrameAppKit: rightIslandAppKit, edge: .right, screen: dragScreenPrimary)

    expect(
        unpinTop.maxY < topIslandAppKit.minY
            && abs(unpinTop.midX - topIslandAppKit.midX) <= 1
            && unpinBot.minY > botIslandAppKit.maxY
            && abs(unpinBot.midX - botIslandAppKit.midX) <= 1
            && unpinLeft.minX > leftIslandAppKit.maxX
            && abs(unpinLeft.midY - leftIslandAppKit.midY) <= 1
            && unpinRight.maxX < rightIslandAppKit.minX
            && abs(unpinRight.midY - rightIslandAppKit.midY) <= 1
            && dragScreenPrimary.visibleFrameAppKit.contains(unpinTop)
            && dragScreenPrimary.visibleFrameAppKit.contains(unpinBot)
            && dragScreenPrimary.visibleFrameAppKit.contains(unpinLeft)
            && dragScreenPrimary.visibleFrameAppKit.contains(unpinRight),
        "DisplayGeometry.islandUnpinZoneRectAppKit positions Plan A unpin capsule cleanly along all 4 island edges"
    )

    // v3: Legacy app-layer settings migration & decoupled 3-tier Island / Ring architecture
    let legacyRunningAllJSON = """
    {"radialAppSource": "running_only", "showInactiveAppsInRing": true}
    """.data(using: .utf8)!
    let legacyPinnedRunningJSON = """
    {"radialAppSource": "pinned_only", "showInactiveAppsInRing": false}
    """.data(using: .utf8)!
    let explicitRunningAllJSON = """
    {"radialAppContent": "running_all"}
    """.data(using: .utf8)!
    let migratedRunningAll = try JSONDecoder().decode(StageSettings.self, from: legacyRunningAllJSON)
    let migratedPinnedRunning = try JSONDecoder().decode(StageSettings.self, from: legacyPinnedRunningJSON)
    let decodedExplicitRunningAll = try JSONDecoder().decode(StageSettings.self, from: explicitRunningAllJSON)
    let minimalContent = try JSONDecoder().decode(StageSettings.self, from: "{}".data(using: .utf8)!)
    expect(
        migratedRunningAll.radialAppContent == .pinnedAll
            && migratedPinnedRunning.radialAppContent == .pinnedRunning
            && decodedExplicitRunningAll.radialAppContent == .pinnedAll
            && minimalContent.radialAppContent == .pinnedAll,
        "Legacy radialAppSource / running_all / showInactiveAppsInRing migrate cleanly to RadialAppContentMode"
    )

    // Clock position labels match 12-o'clock clockwise radial sectors
    expect(
        (0..<4).map { StageSettings.clockPositionLabel(index: $0, total: 4) } == ["12:00", "3:00", "6:00", "9:00"]
            && (0..<6).map { StageSettings.clockPositionLabel(index: $0, total: 6) } == ["12:00", "2:00", "4:00", "6:00", "8:00", "10:00"]
            && (0..<8).map { StageSettings.clockPositionLabel(index: $0, total: 8) } == ["12:00", "1:30", "3:00", "4:30", "6:00", "7:30", "9:00", "10:30"],
        "StageSettings.clockPositionLabel maps radial slots cleanly to 12-hour clock directions"
    )

    // v3: One-time migration resets pre-v3 standalone split triggers (e.g. Left Control) to None, preserving post-v3 explicit edits
    let preV3JSON = """
    {"splitKeyboardMode": "modifier_hold", "splitModifierKey": "left_control", "splitMouseTrigger": "option_middle", "splitRingHotkeyEnabled": true, "splitRingShortcut": {"keyCode": 1, "modifiers": 2}}
    """.data(using: .utf8)!
    var migratedSettings = try JSONDecoder().decode(StageSettings.self, from: preV3JSON)
    let versionBeforeMigration = migratedSettings.settingsVersion
    let didMigrateFirst = migratedSettings.migrateIfNeeded()
    let resetSnapshot = (
        migratedSettings.settingsVersion == StageSettings.currentSettingsVersion
            && migratedSettings.splitKeyboardMode == .disabled
            && migratedSettings.splitMouseTrigger == .disabled
            && !migratedSettings.splitRingHotkeyEnabled
            && migratedSettings.splitRingShortcut == nil
    )
    migratedSettings.splitKeyboardMode = .modifierHold
    migratedSettings.splitModifierKey = .leftControl
    let didMigrateSecond = migratedSettings.migrateIfNeeded()
    expect(
        versionBeforeMigration == 2
            && didMigrateFirst
            && resetSnapshot
            && !didMigrateSecond
            && migratedSettings.splitKeyboardMode == .modifierHold
            && migratedSettings.splitModifierKey == .leftControl,
        "v3 migrateIfNeeded resets pre-v3 standalone split triggers once while preserving post-v3 user customizations"
    )

    // v4: Option+Space migrates to Cursor Island while preserving custom toggle shortcuts
    let preV4DefaultJSON = """
    {"settingsVersion": 3, "toggleHotkey": "option_space"}
    """.data(using: .utf8)!
    var migratedV4Default = try JSONDecoder().decode(StageSettings.self, from: preV4DefaultJSON)
    let didMigV4 = migratedV4Default.migrateIfNeeded()
    let customToggleCombo = CustomKeyCombo(keyCode: 40, modifiers: CustomKeyCombo.modCommand | CustomKeyCombo.modShift)
    let preV4CustomJSON = """
    {"settingsVersion": 3, "toggleHotkey": "option_space", "customToggleShortcut": {"keyCode": 40, "modifiers": 12}}
    """.data(using: .utf8)!
    var migratedV4Custom = try JSONDecoder().decode(StageSettings.self, from: preV4CustomJSON)
    _ = migratedV4Custom.migrateIfNeeded()
    expect(
        didMigV4
            && migratedV4Default.settingsVersion == StageSettings.currentSettingsVersion
            && migratedV4Default.toggleHotkey == .disabled
            && migratedV4Default.effectiveToggleShortcut == nil
            && migratedV4Default.effectiveCursorIslandShortcut == .optionSpace
            && migratedV4Custom.effectiveToggleShortcut == customToggleCombo
            && migratedV4Custom.effectiveCursorIslandShortcut == .optionSpace,
        "v4 migrateIfNeeded promotes Option+Space to Cursor Island while preserving customized Toggle Dynamic Island shortcuts"
    )

    // DisplayGeometry.cursorIslandFrameAppKit: centering, anchorRatioX, edge clamping & secondary display
    let primaryCursorScr = DisplayGeometry.ScreenInfo(
        id: "cursor-primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944),
        primaryHeight: 982
    )
    let extCursorScr = DisplayGeometry.ScreenInfo(
        id: "cursor-ext",
        frameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1055),
        primaryHeight: 982
    )
    let centeredCI = DisplayGeometry.cursorIslandFrameAppKit(
        anchorAppKit: CGPoint(x: 756, y: 460),
        islandSize: CGSize(width: 420, height: 68),
        topHeadroom: 54,
        screen: primaryCursorScr
    )
    let leftEdgeCI = DisplayGeometry.cursorIslandFrameAppKit(
        anchorAppKit: CGPoint(x: 18, y: 400),
        islandSize: CGSize(width: 420, height: 68),
        topHeadroom: 54,
        screen: primaryCursorScr
    )
    let topRightCI = DisplayGeometry.cursorIslandFrameAppKit(
        anchorAppKit: CGPoint(x: 1500, y: 940),
        islandSize: CGSize(width: 420, height: 68),
        topHeadroom: 54,
        screen: primaryCursorScr
    )
    let extCI = DisplayGeometry.cursorIslandFrameAppKit(
        anchorAppKit: CGPoint(x: -1880, y: 500),
        islandSize: CGSize(width: 420, height: 68),
        topHeadroom: 54,
        screen: extCursorScr
    )
    expect(
        abs(centeredCI.capsule.midX - 756) <= 1
            && abs(centeredCI.anchorRatioX - 0.5) < 0.02
            && primaryCursorScr.visibleFrameAppKit.contains(centeredCI.panel)
            && leftEdgeCI.capsule.minX >= primaryCursorScr.visibleFrameAppKit.minX + 12
            && leftEdgeCI.anchorRatioX <= 0.12
            && primaryCursorScr.visibleFrameAppKit.contains(topRightCI.panel)
            && topRightCI.anchorRatioX >= 0.88
            && extCursorScr.visibleFrameAppKit.contains(extCI.panel)
            && extCI.capsule.minX >= extCursorScr.visibleFrameAppKit.minX + 12,
        "DisplayGeometry.cursorIslandFrameAppKit centers under cursor, clears top headroom, and clamps cleanly across primary and secondary edges"
    )

    // Decoupled 3-tier AppListSourceMode + RadialAppContentMode + per-app pinInIsland / pinInRing + independent ringAppOrder
    let legacyAppJSON = """
    {"bundleIdentifier": "com.legacy.app", "displayName": "Legacy", "appPath": "/Applications/Legacy.app"}
    """.data(using: .utf8)!
    let decodedLegacyApp = try JSONDecoder().decode(StageAppItem.self, from: legacyAppJSON)
    let splitPinApp = StageAppItem(
        bundleIdentifier: "com.split.pin",
        displayName: "SplitPin",
        appPath: "/Applications/SplitPin.app",
        pinInIsland: true,
        pinInRing: false
    )
    let decodedSplitPinApp = try JSONDecoder().decode(StageAppItem.self, from: try JSONEncoder().encode(splitPinApp))
    L10n.setLanguage(.zhHans)
    let zhSourceLabelsOK = AppListSourceMode.allCases.allSatisfy { !$0.label.isEmpty && !$0.detail.isEmpty }
        && RadialAppContentMode.allCases.allSatisfy { !$0.label.isEmpty && !$0.detail.isEmpty }
        && AppManagerTab.allCases.allSatisfy { !$0.label.isEmpty }
    L10n.setLanguage(.en)
    let enSourceLabelsOK = AppListSourceMode.allCases.allSatisfy { !$0.label.isEmpty && !$0.detail.isEmpty }
        && RadialAppContentMode.allCases.allSatisfy { !$0.label.isEmpty && !$0.detail.isEmpty }
        && AppManagerTab.allCases.allSatisfy { !$0.label.isEmpty }
    L10n.setLanguage(.zhHans)
    let defaultSourceSettings = StageSettings()
    expect(
        decodedLegacyApp.pinInIsland
            && decodedLegacyApp.pinInRing
            && decodedSplitPinApp.pinInIsland
            && !decodedSplitPinApp.pinInRing
            && zhSourceLabelsOK
            && enSourceLabelsOK
            && defaultSourceSettings.islandAppSource == .pinnedAndRunning
            && defaultSourceSettings.radialAppContent == .pinnedAll
            && defaultSourceSettings.radialMaxAppCount == 10,
        "StageAppItem decoupled pin flags, localized layer enums, and StageSettings defaults encode/decode cleanly"
    )

    let pinBoth = StageAppItem(bundleIdentifier: "com.app.both", displayName: "Both", appPath: "/A/Both.app", pinInIsland: true, pinInRing: true)
    let pinIslandOnly = StageAppItem(bundleIdentifier: "com.app.island", displayName: "IslandOnly", appPath: "/A/I.app", pinInIsland: true, pinInRing: false)
    let pinRingOnly = StageAppItem(bundleIdentifier: "com.app.ring", displayName: "RingOnly", appPath: "/A/R.app", pinInIsland: false, pinInRing: true)
    let pinRing2 = StageAppItem(bundleIdentifier: "com.app.ring2", displayName: "Ring2", appPath: "/A/R2.app", pinInIsland: true, pinInRing: true)
    let trans1 = StageAppItem(bundleIdentifier: "com.app.trans1", displayName: "Trans1", appPath: "/A/T1.app")
    let trans2 = StageAppItem(bundleIdentifier: "com.app.trans2", displayName: "Trans2", appPath: "/A/T2.app")
    let transIgnored = StageAppItem(bundleIdentifier: "com.app.ignored", displayName: "Ignored", appPath: "/A/Ig.app")
    let pinnedPool = [pinBoth, pinIslandOnly, pinRingOnly, pinRing2]
    let runningPool = [pinBoth, pinRingOnly, trans1, trans2, transIgnored]
    let runningIDSet: Set<String> = ["com.app.both", "com.app.ring", "com.app.trans1", "com.app.trans2", "com.app.ignored"]
    let ignoredSet: Set<String> = ["com.app.ignored"]
    let mruTimes: [String: Double] = ["com.app.trans2": 900, "com.app.trans1": 300, "com.app.ring": 600, "com.app.both": 200]

    // Independent ringAppOrder preserves Ring order distinct from apps (Island) order and appends new Ring items
    let customRingOrder = ["com.app.ring2", "com.app.ring"]
    let resolvedRing = StageSettings.resolvedRingPinnedApps(pinnedApps: pinnedPool, ringAppOrder: customRingOrder)
    expect(
        resolvedRing.map(\.bundleIdentifier) == ["com.app.ring2", "com.app.ring", "com.app.both"],
        "StageSettings.resolvedRingPinnedApps maintains independent Ring order and excludes non-Ring items"
    )

    let islandHybrid = StageSettings.composeIslandApps(
        pinnedApps: pinnedPool,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        sourceMode: .pinnedAndRunning
    )
    let islandPinnedOnly = StageSettings.composeIslandApps(
        pinnedApps: pinnedPool,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        sourceMode: .pinnedOnly
    )
    let islandRunningOnly = StageSettings.composeIslandApps(
        pinnedApps: pinnedPool,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        sourceMode: .runningOnly
    )
    expect(
        islandHybrid.pinned.map(\.bundleIdentifier) == ["com.app.both", "com.app.island", "com.app.ring2"]
            && islandHybrid.transientRunning.map(\.bundleIdentifier) == ["com.app.ring", "com.app.trans1", "com.app.trans2"]
            && islandPinnedOnly.transientRunning.isEmpty
            && islandPinnedOnly.all.map(\.bundleIdentifier) == ["com.app.both", "com.app.island", "com.app.ring2"]
            && islandRunningOnly.pinned.map(\.bundleIdentifier) == ["com.app.both"]
            && islandRunningOnly.all.map(\.bundleIdentifier) == ["com.app.both", "com.app.ring", "com.app.trans1", "com.app.trans2"],
        "StageSettings.composeIslandApps keeps strictly fixed Island order, decouples pinInIsland & filters ignored apps"
    )

    let radialPinnedAll = StageSettings.composeRadialApps(
        pinnedApps: pinnedPool,
        ringAppOrder: customRingOrder,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        contentMode: .pinnedAll,
        orderMode: .addedOrder,
        maxAppCount: 6,
        lastUsedTimestamps: mruTimes
    )
    let radialPinnedRunning = StageSettings.composeRadialApps(
        pinnedApps: pinnedPool,
        ringAppOrder: customRingOrder,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        contentMode: .pinnedRunning,
        orderMode: .addedOrder,
        maxAppCount: 6,
        lastUsedTimestamps: mruTimes
    )
    let radialFrequentAll = StageSettings.composeRadialApps(
        pinnedApps: pinnedPool,
        ringAppOrder: customRingOrder,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        contentMode: .pinnedAll,
        orderMode: .frequentFirst,
        lastUsedTimestamps: mruTimes
    )
    let editorFrequentRunning = StageSettings.composeRingEditorApps(
        pinnedApps: pinnedPool,
        ringAppOrder: customRingOrder,
        runningBundleIDs: runningIDSet,
        contentMode: .pinnedRunning,
        orderMode: .frequentFirst,
        lastUsedTimestamps: mruTimes
    )
    expect(
        radialPinnedAll.map(\.bundleIdentifier) == ["com.app.ring2", "com.app.ring", "com.app.both"]
            && radialPinnedRunning.map(\.bundleIdentifier) == ["com.app.ring", "com.app.both"]
            && radialFrequentAll.map(\.bundleIdentifier) == ["com.app.ring", "com.app.both", "com.app.ring2"]
            && editorFrequentRunning.map(\.bundleIdentifier) == ["com.app.ring", "com.app.both", "com.app.ring2"],
        "StageSettings.composeRadialApps and composeRingEditorApps enforce DIY Ring ordering across pinnedAll, pinnedRunning & frequentFirst modes"
    )

    // Verify StageCoordinator.moveRingApp commits visible frequentFirst order and switches cleanly to fixed order
    let ringTmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-ring-order-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: ringTmpDir) }
    MainActor.assumeIsolated {
        let ringCoordStore = PersistenceStore(directoryURL: ringTmpDir)
        let ringCoord = StageCoordinator(persistence: ringCoordStore)
        ringCoord.apps = [pinBoth, pinRingOnly, pinRing2]
        ringCoord.ringAppOrder = ["com.app.ring2", "com.app.ring", "com.app.both"]
        ringCoord.appUsageCounts = ["com.app.ring": 10, "com.app.both": 5, "com.app.ring2": 1]
        ringCoord.settings.radialAppContent = .pinnedAll
        ringCoord.settings.radialAppOrderMode = .frequentFirst
        let frequentOrderBeforeDrag = ringCoord.ringEditorApps.map(\.bundleIdentifier)
        ringCoord.moveRingApp(fromBundleID: "com.app.ring2", toBundleID: "com.app.ring")
        expect(
            frequentOrderBeforeDrag == ["com.app.ring", "com.app.both", "com.app.ring2"]
                && ringCoord.settings.radialAppOrderMode == .addedOrder
                && ringCoord.ringEditorApps.map(\.bundleIdentifier) == ["com.app.ring2", "com.app.ring", "com.app.both"],
            "StageCoordinator.moveRingApp commits dragged visual order and switches back to addedOrder cleanly"
        )
    }
}

// 6. Manual curation check: scanAllInstalledApps works cleanly for manual picker
do {
    let discovery = AppDiscoveryService()
    let all = discovery.scanAllInstalledApps()
    expect(all.count >= 5, "Installed apps scanner available for manual '+' picker (\(all.count) apps)")
}

// 7. Regression tests for v4 customToggleShortcut migration & 3-tier StageCoordinator invariants
do {
    var legacyCustomOptionSpace = StageSettings()
    legacyCustomOptionSpace.settingsVersion = 3
    legacyCustomOptionSpace.toggleHotkey = .optionSpace
    legacyCustomOptionSpace.customToggleShortcut = .optionSpace
    legacyCustomOptionSpace.migrateIfNeeded()

    var legacyCustomOther = StageSettings()
    legacyCustomOther.settingsVersion = 3
    legacyCustomOther.customToggleShortcut = CustomKeyCombo(keyCode: 12, modifiers: CustomKeyCombo.modControl | CustomKeyCombo.modOption)
    legacyCustomOther.migrateIfNeeded()

    expect(
        legacyCustomOptionSpace.customToggleShortcut == nil
            && legacyCustomOptionSpace.toggleHotkey == .disabled
            && legacyCustomOptionSpace.effectiveToggleShortcut == nil
            && legacyCustomOptionSpace.effectiveCursorIslandShortcut == .optionSpace
            && legacyCustomOther.customToggleShortcut == CustomKeyCombo(keyCode: 12, modifiers: CustomKeyCombo.modControl | CustomKeyCombo.modOption)
            && legacyCustomOther.effectiveToggleShortcut != nil,
        "v4 migrateIfNeeded clears colliding custom Option+Space toggle shortcut while preserving distinct custom toggles"
    )

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        let islandA = StageAppItem(bundleIdentifier: "com.test.islandA", displayName: "Island A", appPath: "/Applications/Safari.app", pinInIsland: true, pinInRing: false)
        let islandB = StageAppItem(bundleIdentifier: "com.test.islandB", displayName: "Island B", appPath: "/Applications/TextEdit.app", pinInIsland: true, pinInRing: false)
        let ringOnly = StageAppItem(bundleIdentifier: "com.test.ringOnly", displayName: "Ring Only", appPath: "/Applications/Preview.app", pinInIsland: false, pinInRing: true)

        coord.addApp(islandA, pinInIsland: true, pinInRing: false)
        coord.addApp(islandB, pinInIsland: true, pinInRing: false)
        coord.addApp(ringOnly, pinInIsland: false, pinInRing: true)
        coord.ignoreRunningApp(bundleID: ringOnly.bundleIdentifier)
        coord.setPinState(for: ringOnly, inIsland: true)

        let clearedIgnore = !coord.settings.ignoredRunningBundleIDs.contains(ringOnly.bundleIdentifier)
        let pinnedNow = coord.isPinnedInIsland(ringOnly.bundleIdentifier)

        // Reset ringOnly back to Ring-only and ensure moveApp does not reorder a pinned Island item onto a non-Island target
        coord.setPinState(for: ringOnly, inIsland: false, inRing: true)
        let orderBefore = coord.apps.map(\.bundleIdentifier)
        coord.moveApp(fromBundleID: islandA.bundleIdentifier, toBundleID: ringOnly.bundleIdentifier)
        let orderAfter = coord.apps.map(\.bundleIdentifier)

        coord.saveImmediately()
        let savedExists = FileManager.default.fileExists(atPath: store.configURL.path)

        expect(
            clearedIgnore && pinnedNow && orderBefore == orderAfter && savedExists,
            "StageCoordinator setPinState clears ignoredRunningBundleIDs, moveApp protects pinned Island order, and saveImmediately persists"
        )
    }
}

// 8. System Dock parser, import/mirror behavior & hide-edge-island label compatibility
do {
    let plistXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>persistent-apps</key>
        <array>
            <dict>
                <key>tile-data</key>
                <dict>
                    <key>bundle-identifier</key>
                    <string>com.apple.Safari</string>
                    <key>file-data</key>
                    <dict>
                        <key>_CFURLString</key>
                        <string>file:///Applications/Safari.app/</string>
                    </dict>
                </dict>
            </dict>
            <dict>
                <key>tile-data</key>
                <dict>
                    <key>bundle-identifier</key>
                    <string>com.apple.Notes</string>
                </dict>
            </dict>
            <dict>
                <key>tile-data</key>
                <dict/>
            </dict>
        </array>
    </dict>
    </plist>
    """.data(using: .utf8)!

    let parsedEntries = AppDiscoveryService.parseDockPersistentAppEntries(from: plistXML)
    let decodedRadial = try JSONDecoder().decode(DockShapeMode.self, from: "\"radial_only\"".data(using: .utf8)!)
    expect(
        parsedEntries.count == 2
            && parsedEntries[0].bundleIdentifier == "com.apple.Safari"
            && parsedEntries[0].urlString == "file:///Applications/Safari.app/"
            && parsedEntries[1].bundleIdentifier == "com.apple.Notes"
            && decodedRadial == .radialOnly
            && !DockShapeMode.radialOnly.label.isEmpty,
        "AppDiscoveryService.parseDockPersistentAppEntries parses ordered persistent-apps and DockShapeMode.radialOnly decodes cleanly"
    )

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-dockimport-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)

        let existingIsland = StageAppItem(bundleIdentifier: "com.dock.existing", displayName: "Existing", appPath: "/Applications/Safari.app", pinInIsland: true, pinInRing: false)
        let ringOnlyFavorite = StageAppItem(bundleIdentifier: "com.ring.only", displayName: "Ring Only", appPath: "/Applications/Preview.app", pinInIsland: false, pinInRing: true)
        let sharedApp = StageAppItem(bundleIdentifier: "com.dock.shared", displayName: "Shared", appPath: "/Applications/TextEdit.app", pinInIsland: true, pinInRing: true)
        let dockFirst = StageAppItem(bundleIdentifier: "com.dock.first", displayName: "Dock First", appPath: "/System/Applications/Notes.app", pinInIsland: false, pinInRing: false)
        let dockSecond = StageAppItem(bundleIdentifier: "com.dock.second", displayName: "Dock Second", appPath: "/System/Applications/Calculator.app", pinInIsland: false, pinInRing: false)

        coord.addApp(existingIsland, pinInIsland: true, pinInRing: false)
        coord.addApp(ringOnlyFavorite, pinInIsland: false, pinInRing: true)
        coord.addApp(sharedApp, pinInIsland: true, pinInRing: true)

        let appendResult = coord.applyImportedDockApps([dockFirst, sharedApp], replaceIslandList: false)
        let appendIslandIDs = coord.islandPinnedApps.map(\.bundleIdentifier)
        let ringOrderAfterAppend = coord.ringPinnedApps.map(\.bundleIdentifier)

        let mirrorResult = coord.applyImportedDockApps([dockSecond, sharedApp, dockFirst], replaceIslandList: true)
        let mirrorIslandIDs = coord.islandPinnedApps.map(\.bundleIdentifier)
        let ringOrderAfterMirror = coord.ringPinnedApps.map(\.bundleIdentifier)

        expect(
            appendResult == StageCoordinator.DockImportResult(addedOrUpdated: 1, totalInDock: 2)
                && appendIslandIDs == ["com.dock.existing", "com.dock.shared", "com.dock.first"]
                && ringOrderAfterAppend == ["com.ring.only", "com.dock.shared"]
                && mirrorResult == StageCoordinator.DockImportResult(addedOrUpdated: 3, totalInDock: 3)
                && mirrorIslandIDs == ["com.dock.second", "com.dock.shared", "com.dock.first"]
                && ringOrderAfterMirror == ["com.ring.only", "com.dock.shared"],
            "StageCoordinator.applyImportedDockApps appends missing Dock apps and mirrors Dock order while preserving Loop Ring favorites"
        )
    }
}

// 9. Decoupled Cursor Island vs Edge Island content, auto-promotion on radialOnly, unified speed & number switch choices
do {
    var s = StageSettings()
    let defaultCursorSource = s.cursorIslandAppSource == .pinnedAndRunning
        && s.cursorIslandZones == [.pinnedRunning, .transientRunning, .pinnedStopped]
        && s.floatingIslandLayoutStyle == .dualRow
        && s.islandAppSource == .pinnedAndRunning
    s.setUnifiedAnimationSpeed(.smooth)
    let speedSynced = s.animationSpeed == .smooth && s.islandAnimationSpeed == .smooth && s.ringAnimationSpeed == .smooth

    let legacyRadialJSON = "{\"dockShape\":\"radial_only\",\"islandAppSource\":\"pinned_only\"}".data(using: .utf8)!
    let legacyRadial = try JSONDecoder().decode(StageSettings.self, from: legacyRadialJSON)
    let legacyEdgeJSON = "{\"dockShape\":\"dynamic_island\",\"islandAppSource\":\"pinned_only\"}".data(using: .utf8)!
    let legacyEdge = try JSONDecoder().decode(StageSettings.self, from: legacyEdgeJSON)

    expect(
        defaultCursorSource
            && speedSynced
            && NumberSwitchModifier.selectableCases.count == 4
            && legacyRadial.cursorIslandAppSource == .pinnedOnly
            && legacyEdge.cursorIslandAppSource == .runningOnly,
        "cursorIslandAppSource defaults to pinnedAndRunning with dualRow layout, migrates legacy radialOnly configs cleanly, and setUnifiedAnimationSpeed syncs all speeds"
    )

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-cursor-split-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        coord.updateSettings {
            $0.dockShape = .dynamicIsland
            $0.cursorIslandZones = [.pinnedRunning, .transientRunning]
            $0.syncLegacyIslandSourcesFromZones()
        }
        let pinnedStopped = StageAppItem(bundleIdentifier: "com.fake.unlaunched", displayName: "Stopped", appPath: "/Applications/Notes.app", pinInIsland: true, pinInRing: false)
        coord.addApp(pinnedStopped, pinInIsland: true, pinInRing: false)

        // With cursorIslandAppSource == .runningOnly & islandAppSource == .pinnedAndRunning:
        // displayedApps includes pinnedStopped, while cursorIslandDisplayedApps excludes non-running apps!
        let edgeHasStopped = coord.displayedApps.contains(where: { $0.bundleIdentifier == pinnedStopped.bundleIdentifier })
        let cursorExcludesStopped = !coord.cursorIslandDisplayedApps.contains(where: { $0.bundleIdentifier == pinnedStopped.bundleIdentifier })

        // Turning off Edge Dynamic Island auto-promotes Cursor Island from .runningOnly -> .pinnedAndRunning
        coord.setDockShape(.radialOnly)
        let promotedOnHide = coord.settings.cursorIslandAppSource == .pinnedAndRunning
            && coord.cursorIslandDisplayedApps.contains(where: { $0.bundleIdentifier == pinnedStopped.bundleIdentifier })

        expect(
            edgeHasStopped && cursorExcludesStopped && promotedOnHide,
            "StageCoordinator decouples cursorIslandDisplayedApps from Edge displayedApps and auto-promotes on radialOnly"
        )
    }
}

// Independent keyboard and mouse bindings, including the event-tap Option-Tab path.
do {
    var s = StageSettings()
    let defaults = s
    expect(s.binding(for: .loop) == .hold(.leftOption) && s.binding(for: .cursorDock) == .key(.optionSpace)
        && s.binding(for: .split) == .key(.optionTab) && s.optionTabAction == .split
        && s.binding(for: .edgeDock) == .off && s.binding(for: .moveScreen) == .key(.controlOptionRight)
        && s.binding(for: .numbers) == .off, "Fresh bindings match the onboarding gestures")
    s.setBinding(.key(.optionS), for: .split)
    expect(s.optionTabAction == nil && s.activeSplitRingShortcut == .optionS
        && s.radialKeyboardMode == .modifierHold, "Changing Split Ring releases Option-Tab without remapping Loop")
    let beforeConflict = s
    let duplicate = s.setBinding(.key(.optionSpace), for: .split)
    let holdConflict = s.setBinding(.hold(.controlOption), for: .split)
    expect(!duplicate && !holdConflict && s == beforeConflict, "Duplicate shortcuts and overlapping holds keep the previous binding")
    s.setBinding(.off, for: .split)
    s.setBinding(.off, for: .cursorDock)
    s.setBinding(.off, for: .moveScreen)
    let decoded = try JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(s))
    expect(decoded.optionTabAction == nil && decoded.activeSplitRingShortcut == nil
        && decoded.effectiveCursorIslandShortcut == nil && decoded.cursorIslandEnabled
        && decoded.effectiveMoveScreenShortcut == nil, "Disabling keys survives reload and keeps Cursor Dock available to the mouse")
    s.setBinding(.key(.optionTab), for: .loop)
    s.setBinding(.hold(.leftControl), for: .split)
    expect(s.optionTabAction == .loop && s.binding(for: .split) == .hold(.leftControl)
        && s.conflict(for: .moveScreen, binding: .key(.optionTab)) == .loop,
        "Option-Tab can move to Loop without changing the independent split hold")
    s.setBinding(defaults.binding(for: .loop), for: .loop)
    s.setBinding(defaults.binding(for: .split), for: .split)
    expect(s.optionTabAction == .split && s.radialModifierKey == .leftOption
        && s.effectiveCursorIslandShortcut == nil, "Restoring one gesture preserves unrelated disabled shortcuts")
    let digit = CustomKeyCombo(keyCode: 25, modifiers: CustomKeyCombo.modOption)
    s.setBinding(.key(digit), for: .edgeDock)
    let numberConflict = s.setBinding(.numbers(CustomKeyCombo.modOption), for: .numbers)
    s.setBinding(.off, for: .edgeDock)
    s.setBinding(.numbers(CustomKeyCombo.modOption), for: .numbers)
    expect(!numberConflict && s.conflict(for: .cursorDock, binding: .key(digit)) == .numbers
        && s.binding(for: .numbers).combinations.count == 9, "Number shortcuts reserve all nine keys and detect conflicts in both directions")
    let mouseConflict = s.setMouseBinding(.middle, for: .split)
    s.setMouseBinding(.button(4, 0), for: .cursorDock)
    let repeatedButton = s.setMouseBinding(.button(4, 0), for: .split)
    expect(!mouseConflict && !repeatedButton && s.mouseBinding(for: .cursorDock) == .button(4, 0)
        && s.mouseBinding(for: .split) == .off && s.mouseChordAction == .disabled
        && s.optionTabAction == .split, "Mouse edits never silently move the chord or change keyboard settings")
    let quit = s.setBinding(.key(CustomKeyCombo(keyCode: 7, modifiers: 0)), for: .quickQuit)
    let invalidQuit = s.setBinding(.key(.optionSpace), for: .quickQuit)
    expect(quit && !invalidQuit && s.quickQuitCode == 7 && s.quickQuitKey == "X"
        && s.activeRadialKeyboardShortcut == nil, "Quick quit accepts a single local letter without reserving a global key")
    s.setBinding(.off, for: .quickQuit)
    let restored = try JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(s))
    expect(restored.quickQuitCode == nil && restored.binding(for: .quickQuit) == .off
        && restored.mouseBinding(for: .cursorDock) == .button(4, 0), "Disabled quick quit and custom mouse binding persist")
    let legacy = try JSONDecoder().decode(StageSettings.self, from: Data("{}".utf8))
    expect(legacy.quickQuitCode == 12 && legacy.effectiveMoveScreenShortcut == .controlOptionRight && legacy.effectiveCursorIslandShortcut == .optionSpace
        && legacy.optionTabAction == .split, "Older preferences retain existing shortcuts without new flags")
}

// 10. Mouse Cursor Island trigger config & one-click Option key vs Option+Tab role swap
do {
    var roleSettings = StageSettings()
    let initialDefaults = roleSettings.mouseChordAction == .cursorIsland
        && roleSettings.optionKeyboardRole == .holdAppTabSplit
        && roleSettings.cursorIslandMouseTrigger == .disabled

    roleSettings.applyOptionKeyboardRole(.holdSplitTabApp)
    let swappedToSplitHold = roleSettings.optionKeyboardRole == .holdSplitTabApp
        && roleSettings.splitKeyboardMode == .modifierHold
        && roleSettings.splitModifierKey == .leftOption
        && roleSettings.radialKeyboardMode == .disabled
        && roleSettings.modifierKeyConflicts().isEmpty

    roleSettings.mouseChordAction = .splitRing
    roleSettings.cursorIslandMouseTrigger = .customMouse
    roleSettings.cursorIslandCustomMouseButton = 4
    roleSettings.cursorIslandCustomMouseModifiers = CustomKeyCombo.modOption

    let encoded = try JSONEncoder().encode(roleSettings)
    let decoded = try JSONDecoder().decode(StageSettings.self, from: encoded)
    let legacy = try JSONDecoder().decode(StageSettings.self, from: "{}".data(using: .utf8)!)

    var restored = decoded
    restored.applyOptionKeyboardRole(.holdAppTabSplit)
    let restoredToAppHold = restored.optionKeyboardRole == .holdAppTabSplit
        && restored.radialKeyboardMode == .modifierHold
        && restored.radialModifierKey == .leftOption
        && restored.splitKeyboardMode == .disabled
        && restored.modifierKeyConflicts().isEmpty

    expect(
        initialDefaults
            && swappedToSplitHold
            && decoded.mouseChordAction == .splitRing
            && decoded.cursorIslandMouseTrigger == .customMouse
            && decoded.cursorIslandCustomMouseButton == 4
            && decoded.optionKeyboardRole == .holdSplitTabApp
            && legacy.mouseChordAction == .cursorIsland
            && legacy.optionKeyboardRole == .holdAppTabSplit
            && restoredToAppHold,
        "MouseChordAction, Cursor Island custom mouse button, and Option/Option+Tab role swap encode, decode & swap cleanly"
    )
}

// 11. 3-Zone Dock Builder composition, ordering, presets, legacy migration, and collapsed pill badge preservation
do {
    let appA = StageAppItem(bundleIdentifier: "com.zone.a", displayName: "AppA", appPath: "/Applications/Notes.app", pinInIsland: true, pinInRing: false)
    let appB = StageAppItem(bundleIdentifier: "com.zone.b", displayName: "AppB", appPath: "/Applications/Safari.app", pinInIsland: true, pinInRing: false)
    let appC = StageAppItem(bundleIdentifier: "com.zone.c", displayName: "AppC", appPath: "/Applications/Preview.app", pinInIsland: false, pinInRing: false)
    let runningIDs: Set<String> = [appB.bundleIdentifier, appC.bundleIdentifier]

    // Mutually exclusive bucketing & arbitrary user-chosen zone ordering
    let customComposed = StageSettings.composeIslandZoneGroups(
        pinnedApps: [appA, appB],
        runningRegularApps: [appB, appC],
        runningBundleIDs: runningIDs,
        ignoredRunningBundleIDs: [],
        zones: [.transientRunning, .pinnedStopped, .pinnedRunning, .transientRunning]
    )
    let customOrderOK = customComposed.groups.map(\.zone) == [.transientRunning, .pinnedStopped, .pinnedRunning]
        && customComposed.all.map(\.bundleIdentifier) == [appC.bundleIdentifier, appA.bundleIdentifier, appB.bundleIdentifier]

    // Presets & drag-drop moveDockZone helper
    var presetSettings = StageSettings()
    let defaultDualCursorOK = presetSettings.edgeIslandZones == [.pinnedStopped, .pinnedRunning, .transientRunning]
        && presetSettings.cursorIslandZones == [.pinnedRunning, .transientRunning, .pinnedStopped]
        && presetSettings.floatingIslandLayoutStyle == .dualRow

    presetSettings.applyFullDockPreset()
    let defaultFullDockOK = defaultDualCursorOK
        && presetSettings.isFullDockPreset
        && presetSettings.edgeIslandZones == [.pinnedStopped, .pinnedRunning, .transientRunning]
        && presetSettings.cursorIslandZones == [.pinnedRunning, .transientRunning]

    presetSettings.applySplitIslandsPreset()
    let splitIslandsOK = presetSettings.isSplitIslandsPreset
        && presetSettings.edgeIslandZones == [.pinnedStopped]
        && presetSettings.cursorIslandZones == [.pinnedRunning, .transientRunning]

    presetSettings.applyCursorOnlyPreset()
    let cursorOnlyOK = presetSettings.isCursorOnlyPreset
        && presetSettings.dockShape == .radialOnly
        && presetSettings.cursorIslandZones == [.pinnedStopped, .pinnedRunning, .transientRunning]

    // Reorder within cursor tray & drag from cursor back to dock / onto edge (auto-enabling edge island)
    presetSettings.moveDockZone(.transientRunning, from: .cursor, to: .cursor, onto: .pinnedStopped)
    let reorderedCursorOK = presetSettings.cursorIslandZones == [.transientRunning, .pinnedStopped, .pinnedRunning]

    presetSettings.moveDockZone(.pinnedStopped, from: .cursor, to: .edge)
    let draggedToEdgeOK = presetSettings.dockShape == .dynamicIsland
        && presetSettings.edgeIslandZones == [.pinnedStopped]
        && presetSettings.cursorIslandZones == [.transientRunning, .pinnedRunning]

    // Legacy JSON without edgeIslandZones/cursorIslandZones migrates via DockAppZone.defaultZones(for:)
    let legacyJSON = "{\"dockShape\":\"dynamic_island\",\"islandAppSource\":\"pinned_only\",\"cursorIslandAppSource\":\"running_only\"}".data(using: .utf8)!
    let migrated = try JSONDecoder().decode(StageSettings.self, from: legacyJSON)
    let legacyMigratedOK = migrated.edgeAppList == .shared && migrated.customEdgeAppIDs == nil
        && migrated.edgeIslandZones == [.pinnedStopped, .pinnedRunning]
        && migrated.cursorIslandZones == [.pinnedRunning, .transientRunning]

    // Collapsed pill preserves running apps & notification badges even when Edge Island only shows .pinnedStopped
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-3zone-collapsed-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    var collapsedPreservesRunning = false
    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        coord.updateSettings { $0.applySplitIslandsPreset() }
        coord.addApp(appA, pinInIsland: true, pinInRing: false)
        coord.runningRegularApps = [appC]
        coord.activeBundleID = appC.bundleIdentifier

        // When Edge Island uses Split Islands ([.pinnedStopped]), expanded edge excludes transient/active apps,
        // while collapsedDisplayedApps still keeps running/active apps for passive notification badges.
        let expandedExcludesActive = !coord.displayedApps.contains(where: { $0.bundleIdentifier == appC.bundleIdentifier })
            && coord.displayedApps.contains(where: { $0.bundleIdentifier == appA.bundleIdentifier })
        let collapsedKeepsActive = coord.collapsedDisplayedApps.contains(where: { $0.bundleIdentifier == appC.bundleIdentifier })
        let cursorHasTransient = coord.cursorIslandDisplayedApps.contains(where: { $0.bundleIdentifier == appC.bundleIdentifier })
        collapsedPreservesRunning = expandedExcludesActive && collapsedKeepsActive && cursorHasTransient
    }

    expect(
        customOrderOK
            && defaultFullDockOK
            && splitIslandsOK
            && cursorOnlyOK
            && reorderedCursorOK
            && draggedToEdgeOK
            && legacyMigratedOK
            && collapsedPreservesRunning,
        "3-Zone Dock Builder composes ordered exclusive groups, applies presets, moves zones cleanly, migrates legacy JSON, and keeps collapsed badges"
    )
}

// Preview and live cursor Dock use the same split. Empty rows never occupy space.
do {
    let a = StageAppItem(bundleIdentifier: "test.a", displayName: "A", appPath: "/A.app")
    let b = StageAppItem(bundleIdentifier: "test.b", displayName: "B", appPath: "/B.app")
    let c = StageAppItem(bundleIdentifier: "test.c", displayName: "C", appPath: "/C.app")
    let stopped = IslandZoneGroup(zone: .pinnedStopped, apps: [a])
    let running = IslandZoneGroup(zone: .pinnedRunning, apps: [b])
    let live = IslandZoneGroup(zone: .transientRunning, apps: [c])
    let split = StageSettings.partitionCursorZoneGroups([stopped, running, live], layoutStyle: .dualRow)
    expect(split.isDualRow && split.runningGroups == [running, live] && split.stoppedApps == [a],
           "Cursor Dock places both running groups above stopped pins, regardless of zone order")
    expect(!StageSettings.partitionCursorZoneGroups([stopped, running], layoutStyle: .singleRow).isDualRow
           && !StageSettings.partitionCursorZoneGroups([stopped]).isDualRow
           && !StageSettings.partitionCursorZoneGroups([running, live]).isDualRow
           && !StageSettings.partitionCursorZoneGroups([]).isDualRow,
           "Single-row, stopped-only, running-only and empty cursors do not create a blank second row")
}

MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iring-edge-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = PersistenceStore(directoryURL: dir)
    let coord = StageCoordinator(persistence: store)
    func item(_ id: String) -> StageAppItem {
        StageAppItem(bundleIdentifier: id, displayName: id, appPath: dir.path)
    }
    let a = item("test.a"), b = item("test.b"), c = item("test.c"), d = item("test.d")
    coord.addApp(a, pinInIsland: true, pinInRing: false)
    coord.addApp(b)
    coord.addApp(c, pinInIsland: false, pinInRing: true)
    coord.runningRegularApps = []
    expect(coord.settings.edgeAppList == .shared && coord.displayedApps.map(\.id) == [a.id, b.id]
           && coord.cursorIslandDisplayedApps == coord.displayedApps,
           "Shared Docks include only Dock pins, never stopped Loop-only apps")
    coord.setEdgeDockMode(.running)
    expect(coord.settings.edgeDockMode == .running && coord.displayedApps.isEmpty,
           "Running mode does not show stopped pins")
    coord.setEdgeAppList(.customEdge)
    expect(coord.settings.edgeDockMode == .running && coord.edgePinnedApps == coord.islandPinnedApps
           && coord.displayedApps.isEmpty, "Custom starts from shared pins and retains the running filter")
    coord.setPinState(for: a, inIsland: false)
    coord.setPinState(for: c, inIsland: true, list: .customEdge)
    coord.moveApp(fromBundleID: c.id, toBundleID: a.id, list: .customEdge)
    coord.unpinFromIsland(bundleID: b.id, list: .customEdge)
    coord.ignoreRunningApp(bundleID: d.id)
    let imported = coord.applyImportedDockApps([d, c, d], replaceIslandList: false, list: .customEdge)
    expect(imported.addedOrUpdated == 1 && coord.edgePinnedApps.map(\.id) == [c.id, a.id, d.id]
           && coord.islandPinnedApps.map(\.id) == [b.id] && coord.ringPinnedApps.map(\.id) == [b.id, c.id]
           && coord.settings.ignoredRunningBundleIDs.contains(d.id),
           "Custom edge pinning, reordering, unpinning and importing preserve cursor pins, hidden apps and Loop")
    coord.runningRegularApps = [a, b]
    coord.runtimeInfo = [a.id: AppRuntimeInfo(isRunning: true), b.id: AppRuntimeInfo(isRunning: true)]
    coord.activeBundleID = b.id
    expect(coord.displayedApps.map(\.id) == [a.id] && coord.collapsedDisplayedApps.map(\.id) == [a.id],
           "Custom running excludes unselected running apps, including the active app")
    coord.setEdgeDockMode(.unlaunched)
    expect(coord.displayedApps.map(\.id) == [c.id, d.id] && coord.collapsedDisplayedApps == coord.displayedApps
           && coord.numberShortcutApps == coord.displayedApps && coord.settings.edgeAppList == .customEdge,
           "Custom stopped filters keep order across preview, collapsed Dock and shortcuts")
    coord.launchingBundleIDs = [c.id]
    expect(coord.displayedApps.map(\.id) == [d.id], "Launching removes a selected app from stopped")
    coord.setEdgeDockMode(.running)
    expect(coord.displayedApps.map(\.id) == [c.id, a.id], "Launching adds a selected app in custom order")
    coord.launchingBundleIDs = []
    coord.setEdgeDockMode(.all)
    expect(coord.displayedApps.map(\.id) == [c.id, a.id, d.id] && coord.collapsedDisplayedApps.map(\.id) == [a.id]
           && coord.settings.edgeIslandZones == [.pinnedStopped, .pinnedRunning],
           "Custom All preserves the previous custom format and ordering without unrelated live apps")
    coord.setEdgeDockMode(.off)
    coord.setEdgeDockMode(.unlaunched)
    coord.saveImmediately()
    let saved = StageCoordinator(persistence: store)
    expect(saved.settings.edgeDockMode == .unlaunched && saved.settings.edgeAppList == .customEdge
           && saved.edgePinnedApps.map(\.id) == [c.id, a.id, d.id],
           "The custom source and filter persist independently through disabling and relaunch")
    coord.setEdgeAppList(.shared)
    expect(coord.settings.edgeDockMode == .unlaunched && coord.displayedApps.isEmpty,
           "Stopped mode returns to shared pins without exposing custom or Loop-only apps")
    coord.setEdgeDockMode(.running)
    expect(coord.settings.edgeDockMode == .running && coord.displayedApps.map(\.id) == [b.id, a.id],
           "Running mode restores shared running pins and transient apps")
    coord.setEdgeDockMode(.off)
    expect(coord.settings.edgeDockMode == .off, "Turning the edge Dock off retains both lists")
    coord.setEdgeDockMode(.all)
    coord.applyImportedDockApps([b], replaceIslandList: true)
    coord.saveImmediately()
    let loaded = StageCoordinator(persistence: store)
    expect(loaded.settings.edgeDockMode == .all && loaded.edgePinnedApps.map(\.id) == [b.id],
           "Switching back to shared follows the cursor list after relaunch")
    loaded.setEdgeAppList(.customEdge)
    expect(loaded.edgePinnedApps.map(\.id) == [c.id, a.id, d.id],
           "A dormant custom list survives a shared Dock replacement and relaunch")
    loaded.removeApp(bundleID: c.id)
    loaded.unpinFromIsland(bundleID: a.id, list: .customEdge)
    loaded.unpinFromIsland(bundleID: d.id, list: .customEdge)
    loaded.setEdgeAppList(.shared)
    loaded.setEdgeAppList(.customEdge)
    loaded.saveImmediately()
    let empty = StageCoordinator(persistence: store)
    expect(empty.settings.edgeAppList == .customEdge && empty.settings.edgeDockMode == .all && empty.edgePinnedApps.isEmpty
           && empty.apps.map(\.id) == [b.id], "An intentionally empty custom list stays empty across toggles and relaunch")
}

// 9. InputControlMode UI tab switching preserves simultaneous mouse + trackpad triggers & Island preset cursorIslandEnabled sync
do {
    let legacyMouseJSON = """
    {"radialKeyboardMode":"disabled","splitKeyboardMode":"disabled","radialTrigger":"middle_click_drag"}
    """.data(using: .utf8)!
    let legacyTrackpadJSON = """
    {"radialKeyboardMode":"modifier_hold","radialTrigger":"disabled","splitMouseTrigger":"disabled","cursorIslandMouseTrigger":"disabled"}
    """.data(using: .utf8)!
    let legacyBothJSON = """
    {"inputControlMode":"both","radialKeyboardMode":"modifier_hold","radialTrigger":"middle_click_drag"}
    """.data(using: .utf8)!
    let legacyDefaultJSON = """
    {"radialKeyboardMode":"modifier_hold","radialTrigger":"middle_click_drag"}
    """.data(using: .utf8)!

    let inferredMouse = try JSONDecoder().decode(StageSettings.self, from: legacyMouseJSON)
    let inferredTrackpad = try JSONDecoder().decode(StageSettings.self, from: legacyTrackpadJSON)
    let decodedLegacyBoth = try JSONDecoder().decode(StageSettings.self, from: legacyBothJSON)
    let inferredDefault = try JSONDecoder().decode(StageSettings.self, from: legacyDefaultJSON)

    var dualActive = StageSettings()
    dualActive.radialKeyboardMode = .keyCombo
    dualActive.radialKeyboardShortcut = .optionQ
    dualActive.splitKeyboardMode = .keyCombo
    dualActive.splitRingShortcut = .optionS
    dualActive.cursorIslandEnabled = true
    dualActive.cursorIslandShortcut = .optionSpace
    dualActive.radialTrigger = .customMouse
    dualActive.radialCustomMouseButton = 4

    dualActive.applyInputControlMode(.mouse)
    let mouseTabKeepsKeyboardActive = (
        dualActive.inputControlMode == .mouse
            && dualActive.effectiveCursorIslandShortcut == .optionSpace
            && dualActive.activeRadialKeyboardShortcut == .optionQ
            && dualActive.activeSplitRingShortcut == .optionS
            && dualActive.radialCustomMouseButton == 4
            && dualActive.radialKeyboardShortcut == .optionQ
    )

    dualActive.radialKeyboardMode = .modifierHold
    dualActive.radialModifierKey = .leftOption
    dualActive.splitKeyboardMode = .modifierHold
    dualActive.splitModifierKey = .leftOption
    let conflictsStillReportedInMouseTab = !dualActive.modifierKeyConflicts().isEmpty

    dualActive.applyInputControlMode(.trackpad)
    let trackpadTabKeepsAllActive = (
        dualActive.inputControlMode == .trackpad
            && dualActive.effectiveCursorIslandShortcut == .optionSpace
            && dualActive.radialCustomMouseButton == 4
            && !dualActive.modifierKeyConflicts().isEmpty
    )

    // Re-enabling cursorIslandEnabled via Island presets
    var islandPresetSync = StageSettings()
    islandPresetSync.cursorIslandEnabled = false
    islandPresetSync.applyCursorOnlyPreset()
    let cursorOnlyEnablesCursor = islandPresetSync.cursorIslandEnabled && islandPresetSync.isCursorOnlyPreset

    islandPresetSync.cursorIslandEnabled = false
    islandPresetSync.applySplitIslandsPreset()
    let splitEnablesCursor = islandPresetSync.cursorIslandEnabled && islandPresetSync.isSplitIslandsPreset

    islandPresetSync.cursorIslandEnabled = false
    islandPresetSync.applyFullDockPreset()
    let fullDockEnablesCursor = islandPresetSync.cursorIslandEnabled && islandPresetSync.isFullDockPreset

    expect(
        inferredMouse.inputControlMode == .mouse
            && inferredTrackpad.inputControlMode == .trackpad
            && decodedLegacyBoth.inputControlMode == .trackpad
            && inferredDefault.inputControlMode == .trackpad
            && mouseTabKeepsKeyboardActive
            && conflictsStillReportedInMouseTab
            && trackpadTabKeepsAllActive
            && cursorOnlyEnablesCursor
            && splitEnablesCursor
            && fullDockEnablesCursor,
        "InputControlMode switches active device tab while keeping mouse and keyboard/trackpad triggers simultaneously active, preserves legacy inference, and Island presets sync cursorIslandEnabled"
    )
}

// 10. Keyless window drag snap edges, corners, top snap bar hit-testing, and settings persistence
do {
    let scr = DisplayGeometry.ScreenInfo(
        id: "snap-primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944),
        primaryHeight: 982
    )
    let scrSecondary = DisplayGeometry.ScreenInfo(
        id: "snap-secondary",
        frameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1055),
        primaryHeight: 982
    )

    let vis = scr.visibleFrameQuartz
    let leftMid = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 180, y: vis.midY), on: scr)
    let leftHyst = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 208, y: vis.midY), on: scr, currentZone: .leftTwoThirds)
    let leftHystExit = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 222, y: vis.midY), on: scr, currentZone: .leftTwoThirds)
    let rightMid = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.maxX - 180, y: vis.midY), on: scr)
    let topLeft = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 12, y: vis.minY + 12), on: scr)
    let bottomRight = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.maxX - 12, y: vis.maxY - 12), on: scr)
    let topCenter = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.midX, y: vis.minY + 4), on: scr)
    let centerPoint = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.midX, y: vis.midY), on: scr)

    let secVis = scrSecondary.visibleFrameQuartz
    let secBottomLeft = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: secVis.minX + 5, y: secVis.maxY - 10), on: scrSecondary)

    let offScreenLeftWin = CGRect(x: vis.minX - 95, y: vis.minY + 120, width: 900, height: 600)
    let slightLeftWin = CGRect(x: vis.minX - 15, y: vis.minY + 120, width: 900, height: 600)
    let overflowLeftSnap = DisplayGeometry.windowDragEdgeSnapZone(
        atQuartzPoint: CGPoint(x: vis.minX + 350, y: vis.midY),
        on: scr,
        windowFrameQuartz: offScreenLeftWin
    )
    let overflowNearEdgeSnap = DisplayGeometry.windowDragEdgeSnapZone(
        atQuartzPoint: CGPoint(x: vis.minX + 240, y: vis.midY),
        on: scr,
        windowFrameQuartz: offScreenLeftWin
    )
    let noOverflowSnap = DisplayGeometry.windowDragEdgeSnapZone(
        atQuartzPoint: CGPoint(x: vis.minX + 350, y: vis.midY),
        on: scr,
        windowFrameQuartz: slightLeftWin
    )

    let topLeft22 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 20, y: vis.minY + vis.height * 0.22), on: scr)
    let bottomRight22 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.maxX - 20, y: vis.maxY - vis.height * 0.22), on: scr)
    let leftUpper32 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 20, y: vis.minY + vis.height * 0.32), on: scr)
    let rightLower32 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.maxX - 20, y: vis.maxY - vis.height * 0.32), on: scr)
    let outside220 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 220, y: vis.midY), on: scr)
    let rightOutside220 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.maxX - 220, y: vis.midY), on: scr)
    let secOutside230 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: secVis.minX + 230, y: secVis.midY), on: scrSecondary)
    let outside260 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 260, y: vis.midY), on: scr)

    let basicEdgeOK: Bool = (
        leftMid == .leftHalf
            && leftHyst == .leftTwoThirds
            && leftHystExit == nil
            && rightMid == .rightHalf
            && topLeft == .topLeftQuarter
            && topLeft22 == .topLeftQuarter
            && leftUpper32 == .leftHalf
            && bottomRight == .bottomRightQuarter
            && bottomRight22 == .bottomRightQuarter
            && rightLower32 == .rightHalf
    )
    let fullScreenFrame = DisplayGeometry.windowSnapFrameQuartz(for: .fullScreen, on: scr, outerMargin: 8, splitGap: 8)
    let edgeMiscOK: Bool = (
        topCenter == nil
            && centerPoint == nil
            && secBottomLeft == .bottomLeftQuarter
            && overflowLeftSnap == nil
            && overflowNearEdgeSnap == nil
            && noOverflowSnap == nil
            && DisplayGeometry.WindowSnapZone.allCases.count == 9
            && fullScreenFrame == scr.frameQuartz.integral
    )
    let propEdgeOK: Bool = (
        outside220 == nil
            && rightOutside220 == nil
            && secOutside230 == nil
            && outside260 == nil
    )
    let edgeZonesPass: Bool = basicEdgeOK && edgeMiscOK && propEdgeOK

    let stage = DisplayGeometry.fullStageFrameQuartz(on: scr, margin: 8)
    let fLeft = DisplayGeometry.windowSnapFrameQuartz(for: .leftHalf, on: scr, outerMargin: 8, splitGap: 8)
    let fRight = DisplayGeometry.windowSnapFrameQuartz(for: .rightHalf, on: scr, outerMargin: 8, splitGap: 8)
    let fTwoThirds = DisplayGeometry.windowSnapFrameQuartz(for: .leftTwoThirds, on: scr, outerMargin: 8, splitGap: 8)
    let fOneThirdR = DisplayGeometry.windowSnapFrameQuartz(for: .rightOneThird, on: scr, outerMargin: 8, splitGap: 8)
    let paired = DisplayGeometry.pairedSplitFramesQuartz(splitRatio: 0.65, on: scr, outerMargin: 8, splitGap: 8)

    let flushLeft = DisplayGeometry.windowSnapFrameQuartz(for: .leftHalf, on: scr, outerMargin: 0, splitGap: 0)
    let flushRight = DisplayGeometry.windowSnapFrameQuartz(for: .rightHalf, on: scr, outerMargin: 0, splitGap: 0)
    let flushPaired = DisplayGeometry.pairedSplitFramesQuartz(splitRatio: 0.65, on: scr, outerMargin: 0, splitGap: 0)

    let halvesGapOK: Bool = (fRight.minX - fLeft.maxX) == 8 && fLeft.minX == stage.minX && fRight.maxX == stage.maxX
    let twoOneGapOK: Bool = (fOneThirdR.minX - fTwoThirds.maxX) == 8 && fTwoThirds.width > fLeft.width
    let pairedGapOK: Bool = (paired.right.minX - paired.left.maxX) == 8 && paired.dividerX == paired.left.maxX + 4
    let flushHalvesOK: Bool = flushLeft.minX == vis.minX && flushLeft.maxX == flushRight.minX && flushRight.maxX == vis.maxX
    let flushPairedOK: Bool = (
        flushPaired.left.minX == vis.minX
            && flushPaired.left.maxX == flushPaired.right.minX
            && flushPaired.right.maxX == vis.maxX
            && flushPaired.dividerX == flushPaired.left.maxX
    )
    let helpersOK: Bool = (
        DisplayGeometry.WindowSnapZone.leftHalf.complementaryZone == .rightHalf
            && DisplayGeometry.WindowSnapZone.leftTwoThirds.complementaryZone == .rightOneThird
            && DisplayGeometry.WindowSnapZone.leftHalf.scrollCycledZone == .leftTwoThirds
    )
    let framesAlignPass: Bool = halvesGapOK && twoOneGapOK && pairedGapOK && flushHalvesOK && flushPairedOK && helpersOK

    let snapL = AXWindowController.OnScreenWindowSnapshot(windowNumber: 101, pid: 201, layer: 0, frameQuartz: flushLeft)
    let snapR = AXWindowController.OnScreenWindowSnapshot(windowNumber: 102, pid: 202, layer: 0, frameQuartz: flushRight)
    let snapCover = AXWindowController.OnScreenWindowSnapshot(windowNumber: 103, pid: 203, layer: 0, frameQuartz: vis)
    let snapMaxL = AXWindowController.OnScreenWindowSnapshot(windowNumber: 101, pid: 201, layer: 0, frameQuartz: vis)
    let divX = flushLeft.maxX
    let divY = vis.midY

    let zUnobstructed: Bool = AXWindowController.resolveUnobstructedSplitPair(
        in: [snapL, snapR],
        leftWindowNumber: 101,
        rightWindowNumber: 102,
        dividerXQuartz: divX,
        sampleYQuartz: divY,
        excludingPID: 999
    ) != nil
    let zCovered: Bool = AXWindowController.resolveUnobstructedSplitPair(
        in: [snapCover, snapL, snapR],
        leftWindowNumber: 101,
        rightWindowNumber: 102,
        dividerXQuartz: divX,
        sampleYQuartz: divY,
        excludingPID: 999
    ) == nil
    let zExpandedLeft: Bool = AXWindowController.resolveUnobstructedSplitPair(
        in: [snapMaxL, snapR],
        leftWindowNumber: 101,
        rightWindowNumber: 102,
        dividerXQuartz: divX,
        sampleYQuartz: divY,
        excludingPID: 999
    ) == nil
    let zMissingRight: Bool = AXWindowController.resolveUnobstructedSplitPair(
        in: [snapL],
        leftWindowNumber: 101,
        rightWindowNumber: 102,
        dividerXQuartz: divX,
        sampleYQuartz: divY,
        excludingPID: 999
    ) == nil
    let zOrderPass: Bool = zUnobstructed && zCovered && zExpandedLeft && zMissingRight

    // Adjacent split-pair auto-detection (Ring / Island / Drag / hybrid)
    let snapL2 = AXWindowController.OnScreenWindowSnapshot(windowNumber: 301, pid: 401, layer: 0, frameQuartz: flushLeft)
    let snapR2 = AXWindowController.OnScreenWindowSnapshot(windowNumber: 302, pid: 402, layer: 0, frameQuartz: flushRight)
    let snapFloatA = AXWindowController.OnScreenWindowSnapshot(windowNumber: 401, pid: 501, layer: 0, frameQuartz: CGRect(x: vis.minX + 100, y: vis.minY + 120, width: divX - vis.minX - 100, height: 400))
    let snapFloatB = AXWindowController.OnScreenWindowSnapshot(windowNumber: 402, pid: 502, layer: 0, frameQuartz: CGRect(x: divX, y: vis.minY + 120, width: 400, height: 400))

    let autoDetectExact = SplitSeam.resolve(
        in: [snapL, snapR],
        cursorQuartz: CGPoint(x: divX, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let autoDetectOffset = SplitSeam.resolve(
        in: [snapL, snapR],
        cursorQuartz: CGPoint(x: divX + 14, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let autoDetectNewOverOld = SplitSeam.resolve(
        in: [snapL2, snapR2, snapL, snapR],
        cursorQuartz: CGPoint(x: divX, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let autoRejectNormal: Bool = SplitSeam.resolve(
        in: [snapCover],
        cursorQuartz: CGPoint(x: divX, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let autoRejectCovered: Bool = SplitSeam.resolve(
        in: [snapCover, snapL, snapR],
        cursorQuartz: CGPoint(x: divX, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let autoRejectFloating: Bool = SplitSeam.resolve(
        in: [snapFloatA, snapFloatB],
        cursorQuartz: CGPoint(x: divX, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let autoRejectFar: Bool = SplitSeam.resolve(
        in: [snapL, snapR],
        cursorQuartz: CGPoint(x: vis.minX + 200, y: divY),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let autoDetectPass: Bool = (
        autoDetectExact?.leading.first?.windowNumber == 101 && autoDetectExact?.trailing.first?.windowNumber == 102
            && autoDetectOffset?.leading.first?.windowNumber == 101 && autoDetectOffset?.trailing.first?.windowNumber == 102
            && autoDetectNewOverOld?.leading.first?.windowNumber == 301 && autoDetectNewOverOld?.trailing.first?.windowNumber == 302
            && autoRejectNormal && autoRejectCovered && autoRejectFloating && autoRejectFar
    )

    // Proactive open-slot complementary fill (Island / Ring / shortcuts)
    let snapLeft65 = AXWindowController.OnScreenWindowSnapshot(windowNumber: 501, pid: 601, layer: 0, frameQuartz: flushPaired.left)
    let openRightFromLeft65 = AXWindowController.resolveOpenComplementarySlot(
        in: [snapLeft65],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let openLeftFromRight50 = AXWindowController.resolveOpenComplementarySlot(
        in: [snapR],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let openSlotNone0: Bool = AXWindowController.resolveOpenComplementarySlot(in: [], visibleFrameQuartz: vis, excludingPID: 999) == nil
    let openSlotNone2: Bool = AXWindowController.resolveOpenComplementarySlot(in: [snapL, snapR], visibleFrameQuartz: vis, excludingPID: 999) == nil
    let openSlotSamePID: Bool = AXWindowController.resolveOpenComplementarySlot(in: [snapLeft65], visibleFrameQuartz: vis, excludingPID: 999, targetAppPID: 601) == nil
    let openSlotFullAbove: Bool = AXWindowController.resolveOpenComplementarySlot(in: [snapCover, snapLeft65], visibleFrameQuartz: vis, excludingPID: 999) == nil
    let openSlotLeftOK: Bool = (
        openRightFromLeft65?.anchorIsLeft == true
            && openRightFromLeft65?.fillFrameQuartz.minX == flushPaired.left.maxX
            && openRightFromLeft65?.fillFrameQuartz.maxX == vis.maxX
    )
    let openSlotRightOK: Bool = (
        openLeftFromRight50?.anchorIsLeft == false
            && openLeftFromRight50?.fillFrameQuartz.minX == vis.minX
            && openLeftFromRight50?.fillFrameQuartz.maxX == flushRight.minX
    )
    let openRightFrom23OverOld50 = AXWindowController.resolveOpenComplementarySlot(
        in: [snapLeft65, snapR],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let open23OverOld50OK: Bool = (
        openRightFrom23OverOld50?.anchor.windowNumber == snapLeft65.windowNumber
            && openRightFrom23OverOld50?.anchorIsLeft == true
            && openRightFrom23OverOld50?.fillFrameQuartz.minX == flushPaired.left.maxX
            && openRightFrom23OverOld50?.fillFrameQuartz.maxX == vis.maxX
    )
    let halfH = floor(vis.height * 0.5)
    let quarterRightW = vis.maxX - flushPaired.left.maxX
    let snapOpenTopRightQ = AXWindowController.OnScreenWindowSnapshot(
        windowNumber: 503,
        pid: 603,
        layer: 0,
        frameQuartz: CGRect(x: flushPaired.left.maxX, y: vis.minY, width: quarterRightW, height: halfH)
    )
    let snapOpenBottomRightQ = AXWindowController.OnScreenWindowSnapshot(
        windowNumber: 504,
        pid: 604,
        layer: 0,
        frameQuartz: CGRect(x: flushPaired.left.maxX, y: vis.minY + halfH, width: quarterRightW, height: vis.height - halfH)
    )
    let openComplete12Nil: Bool = AXWindowController.resolveOpenComplementarySlot(
        in: [snapLeft65, snapOpenTopRightQ, snapOpenBottomRightQ],
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let openPartial12 = AXWindowController.resolveOpenComplementarySlot(
        in: [snapOpenTopRightQ, snapLeft65],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let openPartial12OK: Bool = (
        openPartial12?.anchorIsLeft == true
            && openPartial12?.fillFrameQuartz.minX == flushPaired.left.maxX
            && openPartial12?.fillFrameQuartz.minY == snapOpenTopRightQ.frameQuartz.maxY
            && openPartial12?.fillFrameQuartz.maxY == vis.maxY
    )
    let occludeAnchor = AXWindowController.OnScreenWindowSnapshot(
        windowNumber: 505,
        pid: 605,
        layer: 0,
        frameQuartz: CGRect(
            x: snapLeft65.frameQuartz.minX + 40,
            y: vis.minY,
            width: snapLeft65.frameQuartz.width - 40,
            height: vis.height
        )
    )
    let openBuriedAnchorNil: Bool = AXWindowController.resolveOpenComplementarySlot(
        in: [occludeAnchor, snapLeft65],
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let openSlotPass: Bool = (
        openSlotLeftOK && openSlotRightOK && openSlotNone0 && openSlotNone2
            && openSlotSamePID && openSlotFullAbove
            && open23OverOld50OK && openComplete12Nil && openPartial12OK && openBuriedAnchorNil
    )

    // Double-click titlebar complementary fill (preserves native macOS zoom when no single-side split)
    let floatFrame = CGRect(x: vis.minX + 380, y: vis.minY + 120, width: 760, height: 520)
    let snapFloat = AXWindowController.OnScreenWindowSnapshot(windowNumber: 701, pid: 801, layer: 0, frameQuartz: floatFrame)
    let titleClick = CGPoint(x: floatFrame.midX, y: floatFrame.minY + 18)
    let bodyClick = CGPoint(x: floatFrame.midX, y: floatFrame.minY + 140)
    let trafficClick = CGPoint(x: floatFrame.minX + 20, y: floatFrame.minY + 18)

    let dcFillRight = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapLeft65],
        clickedWindow: snapFloat,
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let dcFillLeft = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapR],
        clickedWindow: snapFloat,
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let dcNoAnchor: Bool = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat],
        clickedWindow: snapFloat,
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let dcTwoAnchors: Bool = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapL, snapR],
        clickedWindow: snapFloat,
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let dcBodyNil: Bool = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapLeft65],
        clickedWindow: snapFloat,
        clickQuartz: bodyClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let dcTrafficNil: Bool = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapLeft65],
        clickedWindow: snapFloat,
        clickQuartz: trafficClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let dcDockedNil: Bool = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapR, snapL],
        clickedWindow: snapR,
        clickQuartz: CGPoint(x: flushRight.midX, y: flushRight.minY + 18),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    // At the edge but overlapping its neighbour is not a finished split.
    let dcDockedOverlap = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapR, snapLeft65],
        clickedWindow: snapR,
        clickQuartz: CGPoint(x: flushRight.midX, y: flushRight.minY + 18),
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    // A big window on the right, over the split's left side and over whatever is stacked beneath it.
    let bigRight = CGRect(x: flushLeft.maxX - 160, y: vis.minY + 60, width: flushRight.width + 160, height: vis.height * 0.75)
    let snapBig = AXWindowController.OnScreenWindowSnapshot(windowNumber: 711, pid: 811, layer: 0, frameQuartz: bigRight)
    let snapUnder = AXWindowController.OnScreenWindowSnapshot(
        windowNumber: 712, pid: 811, layer: 0, frameQuartz: bigRight.offsetBy(dx: 40, dy: 20)
    )
    func fillBig(_ below: [AXWindowController.OnScreenWindowSnapshot]) -> AXWindowController.ComplementaryFillTarget? {
        AXWindowController.resolveComplementaryFillForDoubleClick(
            in: [snapBig] + below,
            clickedWindow: snapBig,
            clickQuartz: CGPoint(x: bigRight.midX, y: bigRight.minY + 12),
            visibleFrameQuartz: vis,
            excludingPID: 999
        )
    }
    let bigResults = [fillBig([snapL]), fillBig([snapUnder, snapL]), fillBig([snapL, snapR]), fillBig([snapR, snapUnder, snapL])]
    let dcBigFills = bigResults.allSatisfy { $0?.anchorIsLeft == true && $0?.anchor.windowNumber == 101 && $0.map { abs($0.fillFrameQuartz.minX - flushRight.minX) <= 2 } == true }
    expect(
        dcBigFills && dcDockedOverlap?.anchorIsLeft == true
            && dcDockedOverlap.map { abs($0.fillFrameQuartz.minX - flushPaired.left.maxX) <= 2 } == true,
        "Double-click fills the open side even with windows stacked underneath or while overlapping the split"
    )
    let dcOccludedBuriedRight = AXWindowController.resolveComplementaryFillForDoubleClick(
        in: [snapFloat, snapL, snapCover, snapR],
        clickedWindow: snapFloat,
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let singlePassHit = AXWindowController.resolveDoubleClickFillFromSnapshots(
        in: [snapFloat, snapL, snapCover],
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let singlePassOwnStop = AXWindowController.resolveDoubleClickFillFromSnapshots(
        in: [
            AXWindowController.OnScreenWindowSnapshot(windowNumber: 901, pid: 999, layer: 0, frameQuartz: snapFloat.frameQuartz),
            snapFloat,
            snapL
        ],
        clickQuartz: titleClick,
        visibleFrameQuartz: vis,
        excludingPID: 999,
        stopOnOwnProcess: true
    ) == nil
    let singlePassBlank = AXWindowController.resolveDoubleClickFillFromSnapshots(
        in: [snapL],
        clickQuartz: CGPoint(x: vis.maxX - 40, y: vis.minY + 40),
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let noMiddleDotsInRoles = OptionKeyboardRole.allCases.allSatisfy { !$0.label.contains("·") }
    let candZeroA = AXWindowController.OpenWindowCandidate(
        windowNumber: 0, pid: 1001, bundleID: "com.test.a", appName: "AppA", windowTitle: "AppA", frameQuartz: .zero
    )
    let candZeroB = AXWindowController.OpenWindowCandidate(
        windowNumber: 0, pid: 1002, bundleID: "com.test.b", appName: "AppB", windowTitle: "AppB", frameQuartz: .zero
    )
    let candWin = AXWindowController.OpenWindowCandidate(
        windowNumber: 555, pid: 1003, bundleID: "com.test.c", appName: "AppC", windowTitle: "AppC", frameQuartz: flushRight
    )
    let uniqueCandidateIDs = Set([candZeroA.id, candZeroB.id, candWin.id]).count == 3
    let doubleClickFillPass: Bool = (
        dcFillRight?.anchorIsLeft == true
            && dcFillRight?.fillFrameQuartz.minX == flushPaired.left.maxX
            && dcFillRight?.fillFrameQuartz.maxX == vis.maxX
            && dcFillLeft?.anchorIsLeft == false
            && dcFillLeft?.fillFrameQuartz.minX == vis.minX
            && dcFillLeft?.fillFrameQuartz.maxX == flushRight.minX
            && dcOccludedBuriedRight?.anchor.windowNumber == snapL.windowNumber
            && dcOccludedBuriedRight?.anchorIsLeft == true
            && dcOccludedBuriedRight?.fillFrameQuartz.minX == snapL.frameQuartz.maxX
            && singlePassHit?.windowNumber == snapFloat.windowNumber
            && singlePassHit?.target.anchor.windowNumber == snapL.windowNumber
            && singlePassOwnStop && singlePassBlank && noMiddleDotsInRoles && uniqueCandidateIDs
            && dcNoAnchor && dcTwoAnchors && dcBodyNil && dcTrafficNil && dcDockedNil
    )

    // Live split partner resolution
    let partnerForLeft = AXWindowController.resolvePairedPartner(
        forPID: 201,
        in: [snapL, snapR],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let partnerForRight = AXWindowController.resolvePairedPartner(
        forPID: 202,
        in: [snapL, snapR],
        visibleFrameQuartz: vis,
        excludingPID: 999
    )
    let partnerNoneSingle: Bool = AXWindowController.resolvePairedPartner(
        forPID: 201,
        in: [snapL],
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let partnerNoneFull: Bool = AXWindowController.resolvePairedPartner(
        forPID: 203,
        in: [snapCover],
        visibleFrameQuartz: vis,
        excludingPID: 999
    ) == nil
    let focusGroupPass: Bool = (
        partnerForLeft?.partner.windowNumber == 102 && partnerForLeft?.isPrimaryLeft == true
            && partnerForRight?.partner.windowNumber == 101 && partnerForRight?.isPrimaryLeft == false
            && partnerNoneSingle && partnerNoneFull
    )

    let barRect = DisplayGeometry.topSnapBarFrameQuartz(on: scr)
    let barCards = DisplayGeometry.topSnapBarCardRects(in: barRect.size)
    let barTiles = DisplayGeometry.topSnapBarTileRects(in: barRect.size)
    let card2Zones = barTiles.filter { $0.cardIndex == 2 }.map(\.zone)
    let card3Zones = barTiles.filter { $0.cardIndex == 3 }.map(\.zone)
    var allTilesHit = (
        barCards.count == 5
            && barTiles.count == 12
            && card2Zones == [.fullScreen]
            && card3Zones == [.leftHalf, .topRightQuarter, .bottomRightQuarter]
    )
    for item in barTiles {
        let hitPt = CGPoint(x: barRect.minX + item.rect.midX, y: barRect.minY + item.rect.midY)
        if DisplayGeometry.topSnapBarHitTile(quartzPoint: hitPt, barFrameQuartz: barRect).map({ $0.zone == item.zone && $0.cardIndex == item.cardIndex }) != true {
            allTilesHit = false
        }
    }
    let dragFromBelow = CGPoint(x: vis.midX, y: vis.minY + 180)
    let autoHideScr = DisplayGeometry.ScreenInfo(
        id: "autohide-bar-scr",
        frameAppKit: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1440, height: 900),
        primaryHeight: 900
    )
    let nudgeBelowBarIgnored = !DisplayGeometry.topSnapBarTriggerContains(
        quartzPoint: CGPoint(x: vis.midX, y: vis.minY + 12),
        on: scr
    ) && DisplayGeometry.topSnapBarTriggerDelay(
        quartzPoint: CGPoint(x: vis.midX, y: vis.minY + 12),
        dragStartQuartz: dragFromBelow,
        on: scr
    ) == nil
    let wideOffsetIgnored = !DisplayGeometry.topSnapBarTriggerContains(
        quartzPoint: CGPoint(x: vis.midX + 260, y: scr.frameQuartz.minY + 2),
        on: scr
    )
    let physicalTopFastDelay = DisplayGeometry.topSnapBarTriggerDelay(
        quartzPoint: CGPoint(x: vis.midX, y: scr.frameQuartz.minY + 2),
        dragStartQuartz: dragFromBelow,
        on: scr
    ) == 0.04
    let menuLowerEdgeDwellDelay = DisplayGeometry.topSnapBarTriggerDelay(
        quartzPoint: CGPoint(x: vis.midX, y: vis.minY),
        dragStartQuartz: dragFromBelow,
        on: scr
    ) == 0.14
    let horizontalSlideIgnored = DisplayGeometry.topSnapBarTriggerDelay(
        quartzPoint: CGPoint(x: vis.midX + 20, y: vis.minY + 1),
        dragStartQuartz: CGPoint(x: vis.midX - 60, y: vis.minY + 2),
        on: scr
    ) == nil
    let autoHideMenuOK = DisplayGeometry.topSnapBarTriggerDelay(
        quartzPoint: CGPoint(x: 720, y: 2),
        dragStartQuartz: CGPoint(x: 720, y: 180),
        on: autoHideScr
    ) == 0.04
        && DisplayGeometry.topSnapBarTriggerDelay(
            quartzPoint: CGPoint(x: 720, y: 6),
            dragStartQuartz: CGPoint(x: 720, y: 180),
            on: autoHideScr
        ) == 0.14
        && DisplayGeometry.topSnapBarTriggerDelay(
            quartzPoint: CGPoint(x: 720, y: 14),
            dragStartQuartz: CGPoint(x: 720, y: 180),
            on: autoHideScr
        ) == nil
    let barTriggered = nudgeBelowBarIgnored
        && wideOffsetIgnored
        && physicalTopFastDelay
        && menuLowerEdgeDwellDelay
        && horizontalSlideIgnored
        && autoHideMenuOK
    let fsScreenRect = scr.frameQuartz
    let fsAllowToolbar = AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 240, y: fsScreenRect.minY + 18),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXToolbar", "AXWindow"],
        ancestorSubroles: []
    )
    let fsAllowTitleText = AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.midX, y: fsScreenRect.minY + 24),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXStaticText", "AXWindow"],
        ancestorSubroles: []
    )
    let fsRejectTrafficLight = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 32, y: fsScreenRect.minY + 18),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXButton", "AXWindow"],
        ancestorSubroles: ["AXFullScreenButton"]
    )
    let fsRejectBody = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 240, y: fsScreenRect.minY + 160),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXGroup", "AXWindow"],
        ancestorSubroles: []
    )
    let fsRejectOtherPID = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 240, y: fsScreenRect.minY + 14),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 99,
        frontmostPID: 301,
        ancestorRoles: ["AXMenuBarItem", "AXMenuBar"],
        ancestorSubroles: []
    )
    let fsRejectTab = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 260, y: fsScreenRect.minY + 20),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXRadioButton", "AXTabGroup", "AXWindow"],
        ancestorSubroles: ["AXTabButton"]
    )
    let fsRejectButton = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 320, y: fsScreenRect.minY + 20),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXButton", "AXToolbar", "AXWindow"],
        ancestorSubroles: []
    )
    let fsRejectTextField = !AXWindowController.shouldAllowFullScreenTitlebarDoubleClick(
        clickQuartz: CGPoint(x: fsScreenRect.minX + 420, y: fsScreenRect.minY + 20),
        screenFrameQuartz: fsScreenRect,
        hitElementPID: 301,
        frontmostPID: 301,
        ancestorRoles: ["AXTextField", "AXToolbar", "AXWindow"],
        ancestorSubroles: []
    )
    let fsDoubleClickGateOK = (
        fsAllowToolbar && fsAllowTitleText
            && fsRejectTrafficLight && fsRejectBody && fsRejectOtherPID
            && fsRejectTab && fsRejectButton && fsRejectTextField
    )
    allTilesHit = allTilesHit && fsDoubleClickGateOK

    var snapSettings = StageSettings()
    let defaultsEnabled = snapSettings.windowDragSnapEnabled
        && snapSettings.windowDragSnapTopBarEnabled
        && snapSettings.splitAutoFillEnabled
    snapSettings.windowDragSnapEnabled = false
    snapSettings.windowDragSnapTopBarEnabled = false
    snapSettings.splitAutoFillEnabled = false
    let snapData = try JSONEncoder().encode(snapSettings)
    let decodedSnap = try JSONDecoder().decode(StageSettings.self, from: snapData)
    let decodedPreserved = (!decodedSnap.windowDragSnapEnabled
        && !decodedSnap.windowDragSnapTopBarEnabled
        && !decodedSnap.splitAutoFillEnabled)

    // 10e. Complementary slot status detection (suppress Snap Assist when opposite/complementary side is already split)
    let leftSnapRect = DisplayGeometry.windowSnapFrameQuartz(for: .leftHalf, on: scr, outerMargin: 0, splitGap: 0)
    let rightSnapRect = DisplayGeometry.windowSnapFrameQuartz(for: .rightHalf, on: scr, outerMargin: 0, splitGap: 0)
    let topRightQ = DisplayGeometry.windowSnapFrameQuartz(for: .topRightQuarter, on: scr, outerMargin: 0, splitGap: 0)
    let bottomRightQ = DisplayGeometry.windowSnapFrameQuartz(for: .bottomRightQuarter, on: scr, outerMargin: 0, splitGap: 0)
    let topLeftQ = DisplayGeometry.windowSnapFrameQuartz(for: .topLeftQuarter, on: scr, outerMargin: 0, splitGap: 0)
    let bottomLeftQ = DisplayGeometry.windowSnapFrameQuartz(for: .bottomLeftQuarter, on: scr, outerMargin: 0, splitGap: 0)

    let snapPrimary = AXWindowController.OnScreenWindowSnapshot(windowNumber: 301, pid: 7001, layer: 0, frameQuartz: leftSnapRect)
    let snapRightPartner = AXWindowController.OnScreenWindowSnapshot(windowNumber: 302, pid: 7002, layer: 0, frameQuartz: rightSnapRect)
    let snapFullBg = AXWindowController.OnScreenWindowSnapshot(windowNumber: 303, pid: 7003, layer: 0, frameQuartz: vis)
    let snapTopRightQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 304, pid: 7004, layer: 0, frameQuartz: topRightQ)
    let snapBottomRightQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 305, pid: 7005, layer: 0, frameQuartz: bottomRightQ)
    let snapBottomLeftQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 306, pid: 7006, layer: 0, frameQuartz: bottomLeftQ)

    let statusOppositePaired = AXWindowController.resolveComplementarySlotStatus(
        in: [snapPrimary, snapRightPartner, snapFullBg],
        primaryWindowNumber: 301,
        primaryZone: .leftHalf,
        primaryFrameQuartz: leftSnapRect,
        compZone: .rightHalf,
        compFrameQuartz: rightSnapRect,
        visibleFrameQuartz: vis
    )
    let statusOppositeStackedQuarters = AXWindowController.resolveComplementarySlotStatus(
        in: [snapPrimary, snapTopRightQ, snapBottomRightQ],
        primaryWindowNumber: 301,
        primaryZone: .leftHalf,
        primaryFrameQuartz: leftSnapRect,
        compZone: .rightHalf,
        compFrameQuartz: rightSnapRect,
        visibleFrameQuartz: vis
    )
    let statusQuarterMateOccupied = AXWindowController.resolveComplementarySlotStatus(
        in: [
            AXWindowController.OnScreenWindowSnapshot(windowNumber: 307, pid: 7007, layer: 0, frameQuartz: topLeftQ),
            snapBottomLeftQ,
            snapRightPartner
        ],
        primaryWindowNumber: 307,
        primaryZone: .topLeftQuarter,
        primaryFrameQuartz: topLeftQ,
        compZone: .bottomLeftQuarter,
        compFrameQuartz: bottomLeftQ,
        visibleFrameQuartz: vis
    )
    let statusFullBgOnly = AXWindowController.resolveComplementarySlotStatus(
        in: [snapPrimary, snapFullBg],
        primaryWindowNumber: 301,
        primaryZone: .leftHalf,
        primaryFrameQuartz: leftSnapRect,
        compZone: .rightHalf,
        compFrameQuartz: rightSnapRect,
        visibleFrameQuartz: vis
    )
    let statusEmpty = AXWindowController.resolveComplementarySlotStatus(
        in: [snapPrimary],
        primaryWindowNumber: 301,
        primaryZone: .leftHalf,
        primaryFrameQuartz: leftSnapRect,
        compZone: .rightHalf,
        compFrameQuartz: rightSnapRect,
        visibleFrameQuartz: vis
    )
    let compStatusPass = (statusOppositePaired == .pairedHorizontal(partner: snapRightPartner))
        && (statusOppositeStackedQuarters == .alreadyOccupied)
        && (statusQuarterMateOccupied == .alreadyOccupied)
        && (statusFullBgOnly == .empty)
        && (statusEmpty == .empty)

    expect(
        edgeZonesPass && framesAlignPass && zOrderPass && autoDetectPass && openSlotPass && doubleClickFillPass && focusGroupPass && compStatusPass && allTilesHit && barTriggered && defaultsEnabled && decodedPreserved,
        "Win11 window snap uses proportional 8% edge + 18% quarter hotzones, flush 0-gap splits, Z-order divider guard, adaptive pair detection, complementary slot status guard, open-slot & double-click fill, and Snap-Group focus exemption"
    )
}

// 10b. Shared seams: stacked, one beside a stack, 2x2, gaps, minimum sizes
do {
    typealias Win = SplitSeam.Window
    let vis = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let midX: CGFloat = 720
    let midY: CGFloat = 462
    func win(_ n: CGWindowID, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> Win {
        Win(windowNumber: n, pid: pid_t(n + 1000), layer: 0, frameQuartz: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
    }
    func seam(_ windows: [Win], _ x: CGFloat, _ y: CGFloat) -> SplitSeam? {
        SplitSeam.resolve(in: windows, cursorQuartz: CGPoint(x: x, y: y), visibleFrameQuartz: vis, excludingPID: 999)
    }
    func ids(_ windows: [Win]?) -> Set<CGWindowID> { Set((windows ?? []).map(\.windowNumber)) }

    let tl = win(1, 0, 25, midX, midY), tr = win(2, midX, 25, 1440, midY)
    let bl = win(3, 0, midY, midX, 900), br = win(4, midX, midY, 1440, 900)
    let leftFull = win(5, 0, 25, midX, 900)

    // Top / bottom halves
    let topHalf = win(6, 0, 25, 1440, midY), bottomHalf = win(7, 0, midY, 1440, 900)
    let stacked = seam([topHalf, bottomHalf], 500, midY)
    let moved = stacked?.frames(at: 600)
    expect(
        stacked?.axis == .topBottom && ids(stacked?.leading) == [6] && ids(stacked?.trailing) == [7]
            && stacked?.position == midY
            && moved?.leading == [CGRect(x: 0, y: 25, width: 1440, height: 575)]
            && moved?.trailing == [CGRect(x: 0, y: 600, width: 1440, height: 300)],
        "Stacked windows share a horizontal seam and only their touching edges move"
    )

    // One window beside a stack
    let oneTwo = [leftFull, tr, br]
    let tall = seam(oneTwo, midX, 200)
    let right = seam(oneTwo, 1000, midY)
    expect(
        tall?.axis == .leftRight && ids(tall?.leading) == [5] && ids(tall?.trailing) == [2, 4]
            && tall?.extentMin == 25 && tall?.extentMax == 900
            && right?.axis == .topBottom && ids(right?.leading) == [2] && ids(right?.trailing) == [4],
        "One window beside a stack moves the whole stack sideways and splits the stack vertically"
    )

    // 2x2: rows move on their own until an edge is shared across both columns
    let quad = [tl, tr, bl, br]
    let topRow = seam(quad, midX, 200)
    let leftColumn = seam(quad, 300, midY)
    let shifted = [win(1, 0, 25, 900, midY), win(2, 900, 25, 1440, midY), bl, br]
    let shared = seam(shifted, 300, midY)
    expect(
        ids(topRow?.windows) == [1, 2] && topRow?.axis == .leftRight
            && ids(leftColumn?.windows) == [1, 3] && leftColumn?.axis == .topBottom
            && ids(shared?.windows) == [1, 2, 3, 4]
            && seam(quad, midX, midY) == nil,
        "2x2 seams include exactly the windows that would otherwise overlap or leave a gap"
    )

    // Loose, hidden and covered windows
    let looseTop = win(8, 300, 200, 800, 450), looseBottom = win(9, 300, 450, 800, 700)
    let cover = win(10, 200, 300, 900, 700)
    let hiddenBottom = win(11, 0, midY, 1440, 900)
    expect(
        seam([looseTop, looseBottom], 500, 450) == nil
            && seam([cover, topHalf, bottomHalf], 500, midY) == nil
            && seam([cover, topHalf, bottomHalf], 1200, midY)?.axis == .topBottom
            && ids(seam([topHalf, bottomHalf, hiddenBottom], 500, midY)?.windows) == [6, 7],
        "Seams ignore loose windows, covered stretches and windows hidden behind the split"
    )

    // Gaps, limits and minimum sizes
    let gapSeam = seam([win(12, 8, 33, 716, 892), win(13, 724, 33, 1432, 892)], midX, 400)
    let sloppy = seam([win(14, 0, 25, 1440, 452), win(15, 0, midY, 1440, 900)], 500, 457)
    let gapFrames = gapSeam?.frames(at: 800)
    let target: CGFloat = 700
    let wanted = stacked!.frames(at: target)
    let stubborn = CGRect(x: 0, y: 700, width: 1440, height: 260)
    let settled = stacked!.settledPosition(target, actualLeading: wanted.leading, actualTrailing: [stubborn])
    expect(
        gapSeam?.gap == 8 && gapFrames?.leading.first?.maxX == 796 && gapFrames?.trailing.first?.minX == 804
            && sloppy?.gap == 0
            && stacked?.clamped(0) == 25 + 875 * 0.25 && stacked?.clamped(5000) == 900 - 875 * 0.25
            && abs((stacked?.ratio(at: 25 + 437.5) ?? 0) - 0.5) < 0.001
            && settled == 640
            && stacked!.settledPosition(target, actualLeading: wanted.leading, actualTrailing: wanted.trailing) == target,
        "Seams keep a real layout gap, close leftovers, clamp to 25% and yield to minimum window sizes"
    )
}

// 10c. Ring follows the shared glass clarity
do {
    var s = StageSettings()
    s.glassOpacity = 0
    let solid = s.ringGlassMetrics(isDark: false)
    s.ringFollowsGlassClarity = true
    let clear = s.ringGlassMetrics(isDark: false)
    let reduced = s.ringGlassMetrics(isDark: false, reduceTransparency: true)
    s.glassOpacity = 0.5
    let mid = s.ringGlassMetrics(isDark: false)
    s.glassOpacity = 1
    let full = s.ringGlassMetrics(isDark: false)
    let decoded = try JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(s))
    let legacy = try JSONDecoder().decode(StageSettings.self, from: Data("{}".utf8))
    expect(
        solid.tintAlpha == 0.80 && !solid.isClearGlass && reduced == solid
            && clear.isClearGlass && clear.blurAlpha == 0 && clear.tintAlpha <= 0.12
            && clear.tintAlpha < mid.tintAlpha && mid.tintAlpha < full.tintAlpha
            && full.blurAlpha == 1 && full.tintAlpha > 0.95
            && decoded.ringFollowsGlassClarity && !legacy.ringFollowsGlassClarity,
        "Ring body follows glass clarity only when enabled, and stays solid with Reduce Transparency"
    )
}

// 11. System Dock appearance plist parsing & syncWithSystemDock persistence
do {
    let normalDict: [String: Any] = [
        "tilesize": 48.0,
        "magnification": true,
        "largesize": 72.0,
        "orientation": "left",
        "autohide": false
    ]
    let normalData = try PropertyListSerialization.data(fromPropertyList: normalDict, format: .binary, options: 0)
    let parsedNormal = AppDiscoveryService.parseSystemDockPreferences(from: normalData)

    let extremeDict: [String: Any] = [
        "tilesize": 107.0,
        "magnification": true,
        "largesize": 40.0,
        "orientation": "right",
        "autohide": true
    ]
    let extremeData = try PropertyListSerialization.data(fromPropertyList: extremeDict, format: .binary, options: 0)
    let parsedExtreme = AppDiscoveryService.parseSystemDockPreferences(from: extremeData)

    let magOffDict: [String: Any] = [
        "tilesize": 20.0,
        "magnification": false,
        "orientation": "bottom",
        "autohide": false
    ]
    let magOffData = try PropertyListSerialization.data(fromPropertyList: magOffDict, format: .binary, options: 0)
    let parsedMagOff = AppDiscoveryService.parseSystemDockPreferences(from: magOffData)

    var syncSettings = StageSettings()
    let defaultOff = !syncSettings.syncWithSystemDock
    if let p = parsedNormal {
        syncSettings.syncWithSystemDock = true
        syncSettings.applySystemDockAppearance(
            iconSize: p.iconSize,
            magnificationScale: p.magnificationScale,
            position: p.position,
            pinnedExpanded: p.pinnedExpanded
        )
    }
    let appliedOK = (
        syncSettings.iconSize == 48
            && abs(syncSettings.magnificationScale - 1.50) < 0.001
            && syncSettings.islandPosition == .left
            && syncSettings.dynamicIslandPinned
    )
    let roundTrip = try JSONDecoder().decode(StageSettings.self, from: try JSONEncoder().encode(syncSettings))

    expect(
        parsedNormal != nil
            && parsedExtreme?.iconSize == 64
            && parsedExtreme?.magnificationScale == 1.42
            && parsedExtreme?.position == .right
            && parsedExtreme?.pinnedExpanded == false
            && parsedMagOff?.iconSize == 28
            && parsedMagOff?.magnificationScale == 1.0
            && parsedMagOff?.position == .bottom
            && parsedMagOff?.pinnedExpanded == true
            && defaultOff
            && appliedOK
            && roundTrip.syncWithSystemDock,
        "AppDiscoveryService parses & clamps macOS Dock preferences and StageSettings syncWithSystemDock persists cleanly"
    )
}

// 12. FloatingIslandLayoutStyle defaults, v5 migration, formed-split detection & detach protection
do {
    var layoutSettings = StageSettings()
    let defaultsOK = (layoutSettings.floatingIslandLayoutStyle == .dualRow)
        && (layoutSettings.cursorIslandZones == [.pinnedRunning, .transientRunning, .pinnedStopped])
        && (layoutSettings.edgeIslandZones == [.pinnedStopped, .pinnedRunning, .transientRunning])

    layoutSettings.floatingIslandLayoutStyle = .singleRow
    let layoutRoundTrip = try JSONDecoder().decode(
        StageSettings.self,
        from: try JSONEncoder().encode(layoutSettings)
    )
    let layoutCodableOK = layoutRoundTrip.floatingIslandLayoutStyle == .singleRow

    let v4JSON = """
    {
      "settingsVersion": 4,
      "dockShape": "dynamic_island",
      "cursorIslandEnabled": true,
      "edgeIslandZones": ["pinned_stopped", "pinned_running", "transient_running"],
      "cursorIslandZones": ["pinned_running", "transient_running"]
    }
    """.data(using: .utf8)!
    var v4Migrated = try JSONDecoder().decode(StageSettings.self, from: v4JSON)
    let didMigV5 = v4Migrated.migrateIfNeeded()
    let v5MigrationOK = didMigV5
        && v4Migrated.settingsVersion == StageSettings.currentSettingsVersion
        && v4Migrated.floatingIslandLayoutStyle == .dualRow
        && v4Migrated.cursorIslandZones == [.pinnedRunning, .transientRunning, .pinnedStopped]
        && v4Migrated.edgeIslandZones == [.pinnedStopped, .pinnedRunning, .transientRunning]

    let vis = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let leftHalf = AXWindowController.OnScreenWindowSnapshot(windowNumber: 501, pid: 51, layer: 0, frameQuartz: CGRect(x: 0, y: 25, width: 720, height: 875))
    let rightHalfShort = AXWindowController.OnScreenWindowSnapshot(windowNumber: 502, pid: 52, layer: 0, frameQuartz: CGRect(x: 720, y: 25, width: 720, height: 660))
    let rightHalf = AXWindowController.OnScreenWindowSnapshot(windowNumber: 503, pid: 52, layer: 0, frameQuartz: CGRect(x: 720, y: 25, width: 720, height: 875))
    let topRightQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 504, pid: 53, layer: 0, frameQuartz: CGRect(x: 720, y: 25, width: 720, height: 437))
    let botRightQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 505, pid: 54, layer: 0, frameQuartz: CGRect(x: 720, y: 462, width: 720, height: 438))
    let topLeftQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 506, pid: 55, layer: 0, frameQuartz: CGRect(x: 0, y: 25, width: 720, height: 437))
    let botLeftQ = AXWindowController.OnScreenWindowSnapshot(windowNumber: 507, pid: 56, layer: 0, frameQuartz: CGRect(x: 0, y: 462, width: 720, height: 438))
    let twoThirdLeft = AXWindowController.OnScreenWindowSnapshot(windowNumber: 508, pid: 57, layer: 0, frameQuartz: CGRect(x: 0, y: 25, width: 960, height: 875))
    let oneThirdRight = AXWindowController.OnScreenWindowSnapshot(windowNumber: 509, pid: 58, layer: 0, frameQuartz: CGRect(x: 960, y: 25, width: 480, height: 875))
    let fullFront = AXWindowController.OnScreenWindowSnapshot(windowNumber: 510, pid: 59, layer: 0, frameQuartz: CGRect(x: 0, y: 25, width: 1440, height: 875))

    let formedHalfPair = AXWindowController.resolveFormedSplitWindowSnapshots(in: [leftHalf, rightHalfShort], visibleFrameQuartz: vis)
    let slotOnFormedHalf = AXWindowController.resolveOpenComplementarySlot(in: [leftHalf, rightHalfShort], visibleFrameQuartz: vis, targetAppPID: 99)

    let formedTwoOne = AXWindowController.resolveFormedSplitWindowSnapshots(in: [twoThirdLeft, oneThirdRight], visibleFrameQuartz: vis)
    let slotOnFormedTwoOne = AXWindowController.resolveOpenComplementarySlot(in: [twoThirdLeft, oneThirdRight], visibleFrameQuartz: vis, targetAppPID: 99)

    let formedThreePane = AXWindowController.resolveFormedSplitWindowSnapshots(in: [leftHalf, topRightQ, botRightQ], visibleFrameQuartz: vis)
    let slotOnThreePane = AXWindowController.resolveOpenComplementarySlot(in: [leftHalf, topRightQ, botRightQ], visibleFrameQuartz: vis, targetAppPID: 99)

    let formedQuarters = AXWindowController.resolveFormedSplitWindowSnapshots(in: [topLeftQ, botLeftQ, topRightQ, botRightQ], visibleFrameQuartz: vis)
    let slotOnQuarters = AXWindowController.resolveOpenComplementarySlot(in: [topLeftQ, botLeftQ, topRightQ, botRightQ], visibleFrameQuartz: vis, targetAppPID: 99)

    let formedSingleOnly = AXWindowController.resolveFormedSplitWindowSnapshots(in: [leftHalf], visibleFrameQuartz: vis)
    let openRightSlot = AXWindowController.resolveOpenComplementarySlot(in: [leftHalf], visibleFrameQuartz: vis, targetAppPID: 99)

    let formedCoveredByFull = AXWindowController.resolveFormedSplitWindowSnapshots(in: [fullFront, leftHalf, rightHalf], visibleFrameQuartz: vis)

    let detachedFromLeft = AXWindowController.detachedFloatingFrameIfStuckInSplit(leftHalf.frameQuartz, visibleFrameQuartz: vis)
    let floatingNotDetached = AXWindowController.detachedFloatingFrameIfStuckInSplit(CGRect(x: 240, y: 120, width: 820, height: 620), visibleFrameQuartz: vis)

    let formedSplitGuardsOK = (formedHalfPair.count == 2)
        && (slotOnFormedHalf == nil)
        && (formedTwoOne.count == 2)
        && (slotOnFormedTwoOne == nil)
        && (formedThreePane.count == 3)
        && (slotOnThreePane == nil)
        && (formedQuarters.count == 4)
        && (slotOnQuarters == nil)
        && formedSingleOnly.isEmpty
        && (openRightSlot != nil)
        && formedCoveredByFull.isEmpty
        && (detachedFromLeft != nil && detachedFromLeft!.minX > vis.minX + 40 && detachedFromLeft!.maxX < vis.maxX - 40)
        && (floatingNotDetached == nil)

    expect(
        defaultsOK && layoutCodableOK && v5MigrationOK && formedSplitGuardsOK,
        "FloatingIslandLayoutStyle, v5 migration, formed split protection across 1/2+1/2, 2/3+1/3, 1+2, 2x2, and split-slot detach work cleanly"
    )
}

// 13. Usage frequency ranking & non-destructive onboarding app seeding
do {
    let safari = StageAppItem(bundleIdentifier: "com.apple.Safari", displayName: "Safari", appPath: "/Applications/Safari.app")
    let xcode = StageAppItem(bundleIdentifier: "com.apple.dt.Xcode", displayName: "Xcode", appPath: "/Applications/Xcode.app")
    let slack = StageAppItem(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack", appPath: "/Applications/Slack.app")
    let iringSelf = StageAppItem(bundleIdentifier: "com.iring.mac", displayName: "iRing", appPath: "/Applications/iRing.app")
    let now = Date().timeIntervalSince1970

    let signals: [String: AppDiscoveryService.AppUsageSignal] = [
        safari.bundleIdentifier: .init(bundleIdentifier: safari.bundleIdentifier, useCount: 40, lastUsedTimestamp: now - 3600, isCurrentlyRunning: true, dockOrderIndex: 1),
        slack.bundleIdentifier: .init(bundleIdentifier: slack.bundleIdentifier, useCount: 15, lastUsedTimestamp: now - 10_000, isCurrentlyRunning: true, dockOrderIndex: 0),
        xcode.bundleIdentifier: .init(bundleIdentifier: xcode.bundleIdentifier, useCount: 2, lastUsedTimestamp: now - 200_000, isCurrentlyRunning: false, dockOrderIndex: 2)
    ]

    let ranked = AppDiscoveryService.rankInitialRingAppIDs(
        candidates: [iringSelf, xcode, slack, safari, slack],
        signals: signals,
        maxCount: 8
    )
    let rankingOK = ranked == [safari.bundleIdentifier, slack.bundleIdentifier, xcode.bundleIdentifier]
        && !ranked.contains(iringSelf.bundleIdentifier)

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("iring-onboarding-seed-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    var seedingOK = false
    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        let firstSeed = coord.bootstrapOnboardingAppsIfNeeded(
            dockAppsOverride: [slack, xcode, safari],
            usageSignalsOverride: signals
        )
        let seededMatches = firstSeed.didSeedIsland
            && firstSeed.didSeedRing
            && coord.islandPinnedApps.map(\.bundleIdentifier) == [slack.bundleIdentifier, xcode.bundleIdentifier, safari.bundleIdentifier]
            && coord.ringPinnedApps.map(\.bundleIdentifier) == [safari.bundleIdentifier, slack.bundleIdentifier, xcode.bundleIdentifier]

        // Replay onboarding after user customizes Ring order should NEVER overwrite user list
        coord.updateSettings { $0.radialAppOrderMode = .addedOrder }
        coord.setPinState(for: xcode, inRing: false)
        let replaySeed = coord.bootstrapOnboardingAppsIfNeeded(
            dockAppsOverride: [safari],
            usageSignalsOverride: signals
        )
        let preservedUserList = !replaySeed.didSeedIsland
            && !replaySeed.didSeedRing
            && !coord.ringPinnedApps.contains(where: { $0.bundleIdentifier == xcode.bundleIdentifier })
            && coord.islandPinnedApps.count == 3

        seedingOK = seededMatches && preservedUserList
    }

    expect(
        rankingOK && seedingOK,
        "Onboarding seeds Island from Dock and Loop Ring from usage frequency without overwriting existing user customizations"
    )

    // 14. Live Edge Island onboarding showcase expands from default OFF (.radialOnly) & auto-closes back to OFF
    var showcasePass = false
    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        let initiallyOff = (coord.settings.dockShape == .radialOnly)
        var showcaseStates: [Bool] = []
        var visibilities: [Bool] = []
        var dockFramesUpdated = 0
        var zOrders: [StageCoordinator.DockZOrderMode] = []
        coord.onOnboardingEdgeIslandShowcaseChanged = { showcaseStates.append($0) }
        coord.onDockVisibilityShouldChange = { visibilities.append($0) }
        coord.onDockFrameShouldUpdate = { _, animated in
            if animated { dockFramesUpdated += 1 }
        }
        coord.onDockZOrderShouldUpdate = { zOrders.append($0) }

        coord.pulseEdgeIslandForOnboarding(duration: 10.0, closeEdgeIslandOnStop: true)
        let startedOK = initiallyOff
            && coord.settings.dockShape == .dynamicIsland
            && coord.onboardingEdgeIslandHighlightActive
            && coord.isDynamicIslandExpanded
            && showcaseStates == [true]
            && visibilities.last == true
            && dockFramesUpdated >= 1
            && zOrders.contains(where: { if case .floatingFront = $0 { return true }; return false })

        coord.stopEdgeIslandOnboardingShowcase(collapseIfUnpinned: true)
        let stoppedOK = !coord.onboardingEdgeIslandHighlightActive
            && !coord.isDynamicIslandExpanded
            && coord.settings.dockShape == .radialOnly
            && visibilities.last == false
            && showcaseStates == [true, false]

        showcasePass = startedOK && stoppedOK

        coord.setDockShape(.dynamicIsland)
        coord.isStageHidden = true
        coord.pulseEdgeIslandForOnboarding(duration: 10)
        coord.pulseEdgeIslandForOnboarding(duration: 10)
        coord.stopAllOnboardingShowcases()
        expect(coord.settings.dockShape == .dynamicIsland && coord.isStageHidden,
               "Replaying the Edge Dock demo preserves the existing mode and visibility")
    }
    expect(
        showcasePass,
        "Onboarding Edge Dock showcase temporarily opens from OFF state and auto-closes back to OFF on completion"
    )

    // 15. Live Top Snap Bar onboarding showcase triggers state & callbacks cleanly
    var topBarShowcasePass = false
    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        var topBarStates: [Bool] = []
        coord.onOnboardingTopBarShowcaseChanged = { topBarStates.append($0) }

        coord.previewTopSnapBarForOnboarding(duration: 10.0)
        let activeOK = coord.onboardingTopBarShowcaseActive && topBarStates == [true]
        coord.stopTopSnapBarOnboardingShowcase()
        let stoppedOK = !coord.onboardingTopBarShowcaseActive && topBarStates == [true, false]

        topBarShowcasePass = activeOK && stoppedOK
    }
    expect(
        topBarShowcasePass,
        "Onboarding Top Snap Bar showcase triggers active state, overlay callbacks, and clean dismissal"
    )

    // 16. Cursor Island onboarding demo & stopAllOnboardingShowcases unconditional cleanup
    var cursorAndCleanupPass = false
    MainActor.assumeIsolated {
        let store = PersistenceStore(directoryURL: tmpDir)
        let coord = StageCoordinator(persistence: store)
        coord.updateSettings {
            $0.dockShape = .dynamicIsland
            $0.dynamicIslandPinned = false
        }
        var edgeStates: [Bool] = []
        var cursorStates: [Bool] = []
        var topBarStates: [Bool] = []
        coord.onOnboardingEdgeIslandShowcaseChanged = { edgeStates.append($0) }
        coord.onOnboardingCursorIslandShowcaseChanged = { cursorStates.append($0) }
        coord.onOnboardingTopBarShowcaseChanged = { topBarStates.append($0) }

        coord.pulseEdgeIslandForOnboarding(duration: 10.0)
        coord.previewCursorIslandDemoForOnboarding(duration: 10.0)
        coord.previewTopSnapBarForOnboarding(duration: 10.0)

        let startedAll = coord.onboardingEdgeIslandHighlightActive
            && coord.onboardingCursorIslandShowcaseActive
            && coord.onboardingTopBarShowcaseActive

        coord.stopAllOnboardingShowcases()
        coord.stopAllOnboardingShowcases() // verify idempotent unconditional false dispatch

        let clearedAll = !coord.onboardingEdgeIslandHighlightActive
            && !coord.onboardingCursorIslandShowcaseActive
            && !coord.onboardingTopBarShowcaseActive
            && !coord.isDynamicIslandExpanded
            && coord.settings.dockShape == .dynamicIsland
            && edgeStates == [true, false, false]
            && cursorStates == [true, false, false]
            && topBarStates == [true, false, false]

        cursorAndCleanupPass = startedAll && clearedAll
    }
    expect(
        cursorAndCleanupPass,
        "Stopping all demos clears overlays without disabling the existing Edge Dock"
    )
}

// MARK: - Multi-Window Awareness & AppWindowInspector Tests

do {
    // 1. Title cleanup & duplicate disambiguation
    let cleanedCode = AppWindowInspector.cleanWindowTitle(
        "StageCoordinator.swift — AIStage-dev — Visual Studio Code",
        appName: "Visual Studio Code",
        fallbackIndex: 0
    )
    let cleanedChrome = AppWindowInspector.cleanWindowTitle(
        "GitHub - Google Chrome",
        appName: "Google Chrome",
        fallbackIndex: 0
    )
    let cleanedFallback = AppWindowInspector.cleanWindowTitle("   ", appName: "Finder", fallbackIndex: 1)
    expect(
        cleanedCode == "StageCoordinator.swift — AIStage-dev"
            && cleanedChrome == "GitHub"
            && (cleanedFallback == "窗口 2" || cleanedFallback == "Window 2"),
        "AppWindowInspector.cleanWindowTitle strips trailing app suffixes and provides localized fallback"
    )

    let dupA = AppWindowItem(
        id: "w1", pid: 10, bundleID: "com.google.Chrome", appName: "Chrome",
        rawTitle: "Docs", displayTitle: "Docs", subtitleTag: nil,
        frameQuartz: .zero, normalizedRect: .zero, screenID: nil,
        isSecondaryScreen: false, isMinimized: false, isFullScreen: false,
        isFocused: true, windowNumber: 1, axIndex: 0
    )
    let dupB = AppWindowItem(
        id: "w2", pid: 10, bundleID: "com.google.Chrome", appName: "Chrome",
        rawTitle: "Docs", displayTitle: "Docs", subtitleTag: nil,
        frameQuartz: .zero, normalizedRect: .zero, screenID: nil,
        isSecondaryScreen: false, isMinimized: false, isFullScreen: false,
        isFocused: false, windowNumber: 2, axIndex: 1
    )
    let uniqC = AppWindowItem(
        id: "w3", pid: 10, bundleID: "com.google.Chrome", appName: "Chrome",
        rawTitle: "PR", displayTitle: "PR", subtitleTag: nil,
        frameQuartz: .zero, normalizedRect: .zero, screenID: nil,
        isSecondaryScreen: false, isMinimized: false, isFullScreen: false,
        isFocused: false, windowNumber: 3, axIndex: 2
    )
    let disambiguated = AppWindowInspector.disambiguateTitles([dupA, dupB, uniqC])
    expect(
        disambiguated.map(\.displayTitle) == ["Docs (1)", "Docs (2)", "PR"],
        "AppWindowInspector.disambiguateTitles appends indices only to duplicate titles"
    )

    // 2. Normalized wireframe rects & spatial status tags
    let scr1 = DisplayGeometry.ScreenInfo(
        id: "1",
        frameAppKit: CGRect(x: 0, y: 0, width: 1600, height: 1000),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1600, height: 970),
        primaryHeight: 1000
    )
    let scr2 = DisplayGeometry.ScreenInfo(
        id: "2",
        frameAppKit: CGRect(x: 1600, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: 1600, y: 0, width: 1920, height: 1050),
        primaryHeight: 1000
    )
    let leftHalfRect = CGRect(x: 0, y: 30, width: 800, height: 970)
    let rightHalfRect = CGRect(x: 800, y: 30, width: 800, height: 970)
    let tinyRect = CGRect(x: 1580, y: 980, width: 20, height: 20)

    let normLeft = AppWindowInspector.normalizedWindowRect(frameQuartz: leftHalfRect, on: scr1, isFullScreen: false)
    let normRight = AppWindowInspector.normalizedWindowRect(frameQuartz: rightHalfRect, on: scr1, isFullScreen: false)
    let normFull = AppWindowInspector.normalizedWindowRect(frameQuartz: scr1.frameQuartz, on: scr1, isFullScreen: true)
    let normTiny = AppWindowInspector.normalizedWindowRect(frameQuartz: tinyRect, on: scr1, isFullScreen: false)
    expect(
        abs(normLeft.minX - 0.0) < 0.01 && abs(normLeft.width - 0.5) < 0.01
            && abs(normRight.minX - 0.5) < 0.01 && abs(normRight.width - 0.5) < 0.01
            && abs(normFull.width - 1.0) < 0.01 && abs(normFull.height - 1.0) < 0.01
            && normTiny.width >= 0.14 && normTiny.height >= 0.14
            && normTiny.maxX <= 1.001 && normTiny.maxY <= 1.001,
        "AppWindowInspector.normalizedWindowRect normalizes split halves, fullscreen, and clamps tiny rects"
    )

    let tagMin = AppWindowInspector.spatialStatusTag(frameQuartz: leftHalfRect, screen: scr1, allScreens: [scr1], isMinimized: true, isFullScreen: false, isFocused: true)
    let tagFS = AppWindowInspector.spatialStatusTag(frameQuartz: scr1.frameQuartz, screen: scr1, allScreens: [scr1], isMinimized: false, isFullScreen: true, isFocused: true)
    let tagSec = AppWindowInspector.spatialStatusTag(frameQuartz: CGRect(x: 1620, y: 80, width: 800, height: 600), screen: scr2, allScreens: [scr1, scr2], isMinimized: false, isFullScreen: false, isFocused: false)
    let tagLeft = AppWindowInspector.spatialStatusTag(frameQuartz: leftHalfRect, screen: scr1, allScreens: [scr1], isMinimized: false, isFullScreen: false, isFocused: false)
    let tagRight = AppWindowInspector.spatialStatusTag(frameQuartz: rightHalfRect, screen: scr1, allScreens: [scr1], isMinimized: false, isFullScreen: false, isFocused: false)
    let tagFocus = AppWindowInspector.spatialStatusTag(frameQuartz: CGRect(x: 200, y: 120, width: 900, height: 600), screen: scr1, allScreens: [scr1], isMinimized: false, isFullScreen: false, isFocused: true)
    let noMiddleDots = [tagMin, tagFS, tagSec, tagLeft, tagRight, tagFocus].compactMap { $0 }.allSatisfy { !$0.contains("·") }
    expect(
        tagMin != nil && tagFS != nil && tagSec != nil && tagLeft != nil && tagRight != nil && tagFocus != nil
            && tagMin != tagFS && tagLeft != tagRight && noMiddleDots,
        "AppWindowInspector.spatialStatusTag resolves priority order without middle dots"
    )

    // 3. Window strip layout placement, clamping, top flip & scroll threshold
    let screenVisAppKit = CGRect(x: 0, y: 0, width: 1600, height: 970)
    let centerCapsule = CGRect(x: 600, y: 400, width: 400, height: 68)
    let layoutAbove = AppWindowInspector.windowStripLayout(
        anchorIconCenterAppKit: CGPoint(x: 700, y: 434),
        capsuleFrameAppKit: centerCapsule,
        cardCount: 3,
        screenVisibleAppKit: screenVisAppKit
    )
    let topEdgeCapsule = CGRect(x: 600, y: 900, width: 400, height: 68)
    let layoutBelow = AppWindowInspector.windowStripLayout(
        anchorIconCenterAppKit: CGPoint(x: 50, y: 934),
        capsuleFrameAppKit: topEdgeCapsule,
        cardCount: 5,
        screenVisibleAppKit: screenVisAppKit
    )
    expect(
        layoutAbove.placement == .above
            && !layoutAbove.needsScroll
            && layoutAbove.visualFrame.minY > centerCapsule.maxY
            && layoutAbove.panelFrame.width > layoutAbove.visualFrame.width
            && layoutBelow.placement == .below
            && layoutBelow.needsScroll
            && layoutBelow.visualFrame.maxY < topEdgeCapsule.minY
            && layoutBelow.visualFrame.minX >= screenVisAppKit.minX + 16,
        "AppWindowInspector.windowStripLayout handles above/below flip, edge clamping, and scroll threshold"
    )

    // 4. Safe hover corridor geometry (prevents diagonal flicker when moving from icon to wide strip)
    let anchorIconRect = CGRect(x: 680, y: 410, width: 50, height: 50)
    let inStrip = AppWindowInspector.isPointInSafeCorridor(
        point: CGPoint(x: layoutAbove.visualFrame.minX + 12, y: layoutAbove.visualFrame.midY),
        anchorIconRectAppKit: anchorIconRect,
        stripVisualFrameAppKit: layoutAbove.visualFrame,
        placement: .above
    )
    let inDiagonalCorridor = AppWindowInspector.isPointInSafeCorridor(
        point: CGPoint(
            x: layoutAbove.visualFrame.minX + 40,
            y: (anchorIconRect.maxY + layoutAbove.visualFrame.minY) * 0.5 + 2
        ),
        anchorIconRectAppKit: anchorIconRect,
        stripVisualFrameAppKit: layoutAbove.visualFrame,
        placement: .above
    )
    let farOutside = AppWindowInspector.isPointInSafeCorridor(
        point: CGPoint(x: 1400, y: 200),
        anchorIconRectAppKit: anchorIconRect,
        stripVisualFrameAppKit: layoutAbove.visualFrame,
        placement: .above
    )
    expect(
        inStrip && inDiagonalCorridor && !farOutside,
        "AppWindowInspector.isPointInSafeCorridor protects diagonal pointer transit to strip cards"
    )

    // 5. AppRuntimeInfo.windowCount defaults & equality
    let infoSingle = AppRuntimeInfo(isRunning: true, pid: 42, windowCount: 1)
    let infoMulti = AppRuntimeInfo(isRunning: true, pid: 42, windowCount: 3)
    expect(
        AppRuntimeInfo().windowCount == 0 && infoSingle != infoMulti,
        "AppRuntimeInfo tracks windowCount in equality checks"
    )

    // 6. Wheel / Trackpad window cycling logic (skip active frontmost window 0 on first downward tick)
    let frontJump1 = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: nil,
        windowCount: 3,
        delta: 1,
        firstWindowIsActiveFrontmost: true
    )
    let frontJump2 = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: frontJump1,
        windowCount: 3,
        delta: 1,
        firstWindowIsActiveFrontmost: true
    )
    let frontWrap = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: frontJump2,
        windowCount: 3,
        delta: 1,
        firstWindowIsActiveFrontmost: true
    )
    let bgStart = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: nil,
        windowCount: 3,
        delta: 1,
        firstWindowIsActiveFrontmost: false
    )
    let bgBackWrap = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: nil,
        windowCount: 3,
        delta: -1,
        firstWindowIsActiveFrontmost: false
    )
    let zeroWin = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: nil,
        windowCount: 0,
        delta: 1,
        firstWindowIsActiveFrontmost: true
    )
    let singleWin = AppWindowInspector.nextWheelSelectedWindowIndex(
        currentIndex: nil,
        windowCount: 1,
        delta: 1,
        firstWindowIsActiveFrontmost: true
    )
    expect(
        frontJump1 == 1
            && frontJump2 == 2
            && frontWrap == 0
            && bgStart == 0
            && bgBackWrap == 2
            && zeroWin == nil
            && singleWin == 0,
        "AppWindowInspector.nextWheelSelectedWindowIndex jumps past active frontmost window, wraps cleanly, and handles edge counts"
    )

    // 7. Vertical & horizontal trackpad/wheel polarity normalization
    let vDownNatural = AppWindowInspector.scrollStepDirection(rawDeltaX: 0, rawDeltaY: -8, isDirectionInverted: true)
    let vUpNatural = AppWindowInspector.scrollStepDirection(rawDeltaX: 0, rawDeltaY: 8, isDirectionInverted: true)
    let vDownClassic = AppWindowInspector.scrollStepDirection(rawDeltaX: 0, rawDeltaY: -8, isDirectionInverted: false)
    let hRightNatural = AppWindowInspector.scrollStepDirection(rawDeltaX: 12, rawDeltaY: 0, isDirectionInverted: true)
    let hLeftNatural = AppWindowInspector.scrollStepDirection(rawDeltaX: -12, rawDeltaY: 0, isDirectionInverted: true)
    let hRightClassic = AppWindowInspector.scrollStepDirection(rawDeltaX: -12, rawDeltaY: 0, isDirectionInverted: false)
    let hLeftClassic = AppWindowInspector.scrollStepDirection(rawDeltaX: 12, rawDeltaY: 0, isDirectionInverted: false)
    expect(
        vDownNatural == 1 && vUpNatural == -1 && vDownClassic == 1
            && hRightNatural == 1 && hLeftNatural == -1
            && hRightClassic == 1 && hLeftClassic == -1,
        "AppWindowInspector.scrollStepDirection aligns physical vertical/horizontal scroll polarity consistently"
    )
}

// MARK: - P0-1 Excluded Apps (Auto-Pause) Tests

do {
    let excluded = ["com.figma.Desktop", "org.blenderfoundation.blender"]
    let exactMatch = StageSettings.isAppExcluded(bundleID: "com.figma.Desktop", excludedBundleIDs: excluded)
    let caseMatch = StageSettings.isAppExcluded(bundleID: "ORG.BLENDERFOUNDATION.BLENDER", excludedBundleIDs: excluded)
    let selfNeverExcluded = StageSettings.isAppExcluded(bundleID: "com.iring.mac", excludedBundleIDs: ["com.iring.mac"])
    let emptyFalse = !StageSettings.isAppExcluded(bundleID: "", excludedBundleIDs: excluded)
        && !StageSettings.isAppExcluded(bundleID: nil, excludedBundleIDs: excluded)

    var settings = StageSettings()
    settings.excludedAppBundleIDs = excluded
    let encoded = try JSONEncoder().encode(settings)
    let decoded = try JSONDecoder().decode(StageSettings.self, from: encoded)
    let legacyDecoded = try JSONDecoder().decode(StageSettings.self, from: Data("{}".utf8))

    var coordPass = false
    MainActor.assumeIsolated {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iring-exclude-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PersistenceStore(directoryURL: dir)
        let coord = StageCoordinator(persistence: store)
        coord.setAppExcluded(true, bundleID: "com.figma.Desktop")
        coord.setAppExcluded(true, bundleID: "COM.FIGMA.DESKTOP") // case-insensitive dedupe
        coord.setAppExcluded(true, bundleID: "com.iring.mac") // never self-exclude
        let afterAdd = coord.settings.excludedAppBundleIDs.count == 1
            && coord.isAppExcluded("com.figma.Desktop")
            && !coord.isAppExcluded("com.iring.mac")
        coord.toggleAppExcluded("com.figma.Desktop")
        let afterRemove = coord.settings.excludedAppBundleIDs.isEmpty
            && !coord.isAppExcluded("com.figma.Desktop")
        coordPass = afterAdd && afterRemove
    }

    expect(
        exactMatch && caseMatch && !selfNeverExcluded && emptyFalse
            && decoded.excludedAppBundleIDs == excluded
            && legacyDecoded.excludedAppBundleIDs.isEmpty
            && coordPass,
        "Excluded apps auto-pause helper, JSON round-trip, legacy decode, and coordinator deduplication work cleanly"
    )
}

// MARK: - P2-8 DiagnosticReportBuilder & Runtime Health Tests

do {
    let scr1 = DisplayGeometry.ScreenInfo(
        id: "1",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944),
        primaryHeight: 982
    )
    let summaries = DiagnosticReportBuilder.summarizeScreens([scr1])
    let snap = DiagnosticSnapshot(
        appVersion: "0.1.0-beta.7 (42)",
        macOSVersion: "Version 15.2",
        isAccessibilityTrusted: true,
        isLoopEventTapActive: true,
        isSnapEventTapActive: false,
        dockShape: .radialOnly,
        cursorIslandEnabled: true,
        excludedAppsCount: 2,
        screenSummaries: summaries,
        recentEvents: [DiagnosticEvent(category: "snap_tap", detail: "Re-enabled after timeout")]
    )
    let report = DiagnosticReportBuilder.buildPlainText(from: snap)
    let reportOK = summaries == ["Display 1: 1512x982 origin=(0,0)"]
        && report.contains("Accessibility: OK")
        && report.contains("Loop Event Tap: Active")
        && report.contains("Snap Event Tap: Inactive")
        && report.contains("Edge Dock: Off")
        && report.contains("Cursor Dock: On")
        && report.contains("Disabled Apps Count: 2")
        && report.contains("[snap_tap] Re-enabled after timeout")
        && !report.contains("·")

    var coordHealthOK = false
    MainActor.assumeIsolated {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iring-diag-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PersistenceStore(directoryURL: dir)
        let coord = StageCoordinator(persistence: store)
        for i in 1...15 {
            coord.recordDiagnosticEvent(category: "test", detail: "evt-\(i)")
        }
        coord.setLoopEventTapActive(true)
        coord.setSnapEventTapActive(true)
        let tapsOK = coord.isLoopEventTapActive && coord.isSnapEventTapActive
        let cappedOK = coord.diagnosticEvents.count == 12
            && coord.diagnosticEvents.first?.detail == "evt-4"
            && coord.diagnosticEvents.last?.detail == "evt-15"
        let built = coord.buildDiagnosticReportText()
        coordHealthOK = tapsOK && cappedOK && built.contains("iRing Diagnostics")
    }

    expect(
        reportOK && coordHealthOK,
        "DiagnosticReportBuilder formats sanitized plain-text report and StageCoordinator tracks tap health & 12-event cap"
    )
}

// MARK: - P0-2 SemanticVersion, AppUpdateChecker & autoCheckForUpdates Tests

do {
    let vBeta7 = SemanticVersion("v0.1.0-beta.7")
    let vBeta8 = SemanticVersion("0.1.0-beta.8")
    let vBeta10 = SemanticVersion("0.1.0-beta.10")
    let vStable010 = SemanticVersion("0.1.0")
    let vRc1 = SemanticVersion("0.2.0-rc.1")
    let vStable020 = SemanticVersion("v0.2.0")
    let vInvalidEmpty = SemanticVersion("")
    let vInvalidBad = SemanticVersion("1.2.beta")
    let vInvalidEmptyPre = SemanticVersion("1.0.0-")

    let semverOK: Bool = {
        guard let b7 = vBeta7, let b8 = vBeta8, let b10 = vBeta10,
              let s1 = vStable010, let rc1 = vRc1, let s2 = vStable020 else {
            return false
        }
        return b7 < b8 && b8 < b10 && b10 < s1 && s1 < rc1 && rc1 < s2
            && vInvalidEmpty == nil && vInvalidBad == nil && vInvalidEmptyPre == nil
    }()

    let releasesJSON = """
    [
      {
        "tag_name": "v0.2.0-beta.1",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.2.0-beta.1",
        "draft": true,
        "prerelease": true,
        "published_at": "2026-12-04T12:00:00Z",
        "body": "Draft build",
        "assets": []
      },
      {
        "tag_name": "v0.1.0-beta.13",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.1.0-beta.13",
        "draft": false,
        "prerelease": true,
        "published_at": "2026-12-04T11:00:00Z",
        "body": "## Release Notes\\n- Added Developer ID notarization & in-app update checker",
        "assets": [
          {"name": "iRing-v0.1.0-beta.13-macOS-x86_64.dmg", "browser_download_url": "https://example.com/x86.dmg"},
          {"name": "iRing-v0.1.0-beta.13-macOS-arm64.zip", "browser_download_url": "https://example.com/arm64.zip"},
          {"name": "iRing-v0.1.0-beta.13-macOS-arm64.dmg", "browser_download_url": "https://example.com/arm64.dmg"}
        ]
      },
      {
        "tag_name": "v0.1.0-beta.8",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.1.0-beta.8",
        "draft": false,
        "prerelease": true,
        "published_at": "2026-12-04T10:00:00Z",
        "body": "Previous beta",
        "assets": []
      },
      {
        "tag_name": "v0.1.0-beta.7",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.1.0-beta.7",
        "draft": false,
        "prerelease": true,
        "published_at": "2026-12-04T09:00:00Z",
        "body": "Current",
        "assets": []
      }
    ]
    """.data(using: .utf8)!

    let betaUpdate = AppUpdateChecker.parseLatestUpdate(
        from: releasesJSON,
        currentVersion: "0.1.0-beta.12",
        preferredArch: "arm64"
    )
    let betaSameVersion = AppUpdateChecker.parseLatestUpdate(
        from: releasesJSON,
        currentVersion: "0.1.0-beta.13",
        preferredArch: "arm64"
    )
    let stableIgnoresBeta = AppUpdateChecker.parseLatestUpdate(
        from: releasesJSON,
        currentVersion: "0.1.0",
        preferredArch: "arm64"
    )

    let mixedStableJSON = """
    [
      {
        "tag_name": "v0.3.0-beta.1",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.3.0-beta.1",
        "draft": false,
        "prerelease": true,
        "assets": []
      },
      {
        "tag_name": "v0.2.0",
        "html_url": "https://github.com/GitxHui/iRing/releases/tag/v0.2.0",
        "draft": false,
        "prerelease": false,
        "body": "Stable release with Apple notarization",
        "assets": [
          {"name": "iRing-v0.2.0-macOS-arm64.dmg", "browser_download_url": "https://example.com/v0.2.0-arm64.dmg"}
        ]
      }
    ]
    """.data(using: .utf8)!

    let stableUpdate = AppUpdateChecker.parseLatestUpdate(
        from: mixedStableJSON,
        currentVersion: "0.1.0",
        preferredArch: "arm64"
    )

    let defaultSettings = StageSettings()
    var disabledUpdateSettings = StageSettings()
    disabledUpdateSettings.autoCheckForUpdates = false
    let encodedDisabled = try JSONEncoder().encode(disabledUpdateSettings)
    let decodedDisabled = try JSONDecoder().decode(StageSettings.self, from: encodedDisabled)
    let legacyDecodedAuto = try JSONDecoder().decode(StageSettings.self, from: "{}".data(using: .utf8)!)

    let parserOK = betaUpdate?.displayVersion == "0.1.0-beta.13"
        && betaUpdate?.downloadURL.absoluteString == "https://example.com/arm64.dmg"
        && betaUpdate?.notesSummary == "Added Developer ID notarization & in-app update checker"
        && betaSameVersion == nil
        && stableIgnoresBeta == nil
        && stableUpdate?.displayVersion == "0.2.0"
        && stableUpdate?.downloadURL.absoluteString == "https://example.com/v0.2.0-arm64.dmg"
        && defaultSettings.autoCheckForUpdates == true
        && decodedDisabled.autoCheckForUpdates == false
        && legacyDecodedAuto.autoCheckForUpdates == true

    expect(
        semverOK && parserOK,
        "SemanticVersion ordering, GitHub Releases JSON parsing (arch DMG preference & prerelease filtering), and autoCheckForUpdates settings persistence pass cleanly"
    )
}

// MARK: - Glass Material Metrics & Window Strip Anchoring / Warm Switch Tests

do {
    let baseGlass = StageSettings.resolvedGlassSurfaceMetrics(
        theme: .appleGlass,
        frost: 0.18,
        isDark: false,
        isCompanion: false,
        reduceTransparency: false,
        increaseContrast: false
    )
    let companionLight = StageSettings.resolvedGlassSurfaceMetrics(
        theme: .appleGlass,
        frost: 0.18,
        isDark: false,
        isCompanion: true,
        reduceTransparency: false,
        increaseContrast: false
    )
    let reducedTrans = StageSettings.resolvedGlassSurfaceMetrics(
        theme: .appleGlass,
        frost: 0.18,
        isDark: false,
        isCompanion: false,
        reduceTransparency: true,
        increaseContrast: false
    )
    let highContrast = StageSettings.resolvedGlassSurfaceMetrics(
        theme: .appleGlass,
        frost: 0.18,
        isDark: true,
        isCompanion: false,
        reduceTransparency: false,
        increaseContrast: true
    )
    let obsidianContrast = StageSettings.resolvedGlassSurfaceMetrics(
        theme: .obsidian,
        frost: 0.18,
        isDark: true,
        isCompanion: false,
        reduceTransparency: false,
        increaseContrast: true
    )

    let glassOK = baseGlass.usesBlurBackdrop
        && !baseGlass.isOpaqueFallback
        && companionLight.lightVeilTop > baseGlass.lightVeilTop
        && !reducedTrans.usesBlurBackdrop
        && reducedTrans.isOpaqueFallback
        && reducedTrans.clearBlurOpacity == 0
        && highContrast.outerBorderWidth > baseGlass.outerBorderWidth
        && obsidianContrast.isOpaqueFallback
        && !obsidianContrast.usesBlurBackdrop
        && obsidianContrast.outerBorderWidth > 1.0

    let stripFrame = CGRect(x: 400, y: 500, width: 400, height: 74)
    let ratioCenter = AppWindowInspector.windowStripAnchorRatioX(anchorIconCenterX: 600, stripVisualFrame: stripFrame)
    let ratioLeftClamp = AppWindowInspector.windowStripAnchorRatioX(anchorIconCenterX: 390, stripVisualFrame: stripFrame)
    let ratioRightClamp = AppWindowInspector.windowStripAnchorRatioX(anchorIconCenterX: 820, stripVisualFrame: stripFrame)

    let warmSwitchSame = AppWindowInspector.shouldInstantSwitchWindowStrip(
        isCurrentlyVisible: true,
        currentBundleID: "com.apple.Safari",
        nextBundleID: "com.apple.Safari"
    )
    let warmSwitchOther = AppWindowInspector.shouldInstantSwitchWindowStrip(
        isCurrentlyVisible: true,
        currentBundleID: "com.apple.Safari",
        nextBundleID: "com.microsoft.VSCode"
    )
    let coldSwitch = AppWindowInspector.shouldInstantSwitchWindowStrip(
        isCurrentlyVisible: false,
        currentBundleID: "com.apple.Safari",
        nextBundleID: "com.microsoft.VSCode"
    )

    let stripOK = abs(ratioCenter - 0.5) < 0.001
        && ratioLeftClamp == 0.08
        && ratioRightClamp == 0.92
        && !warmSwitchSame
        && warmSwitchOther
        && !coldSwitch

    expect(
        glassOK && stripOK,
        "Resolved glass accessibility/companion metrics and window strip anchor ratio & warm-switch gating work cleanly"
    )
}

// MARK: - Cursor Dock on the open side of a split, English app names

do {
    typealias Snap = AXWindowController.OnScreenWindowSnapshot
    let vis = CGRect(x: 0, y: 30, width: 1600, height: 970)
    let left = CGRect(x: 0, y: 30, width: 800, height: 970), right = CGRect(x: 800, y: 30, width: 800, height: 970)
    let top = CGRect(x: 0, y: 30, width: 1600, height: 485), bottom = CGRect(x: 0, y: 515, width: 1600, height: 485)
    func open(_ f: CGRect) -> CGRect? { AXWindowController.splitComplementFrame(of: f, visibleFrameQuartz: vis) }
    expect(
        open(left) == right && open(right) == left && open(top) == bottom && open(bottom) == top
            && open(CGRect(x: 0, y: 30, width: 1040, height: 970)) == CGRect(x: 1040, y: 30, width: 560, height: 970)
            && open(CGRect(x: 800, y: 30, width: 800, height: 485)) == CGRect(x: 800, y: 515, width: 800, height: 485),
        "The open side of a half, two-thirds or quarter split is the rest of the screen beside it"
    )
    expect(
        open(vis) == nil && open(CGRect(x: 200, y: 200, width: 800, height: 600)) == nil,
        "A maximised or free-floating window leaves no open side"
    )
    func snap(_ n: CGWindowID, _ f: CGRect) -> Snap { Snap(windowNumber: n, pid: 900 + pid_t(n), layer: 0, frameQuartz: f) }
    func occupied(_ w: [Snap]) -> Bool { AXWindowController.isSplitSlotOccupied(right, in: w, excludingPID: 1) }
    let anchor = snap(1, left)
    expect(
        !occupied([anchor])
            && !occupied([anchor, snap(2, vis)])
            && !occupied([anchor, snap(2, vis), snap(3, right)])
            && !occupied([anchor, snap(2, CGRect(x: 900, y: 200, width: 500, height: 500))])
            && occupied([anchor, snap(2, right)])
            && occupied([anchor, snap(2, CGRect(x: 800, y: 30, width: 800, height: 485))]),
        "Only a window tiled into the open side counts as filling it, not one behind or floating over it"
    )

    var s = StageSettings()
    expect(!s.opensSplitFillPicker, "Nothing opens after a split by default")
    s.splitFillPicker = .windows
    let copy = try? JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(s))
    expect(copy?.splitFillPicker == .windows, "The picker shown after a split is saved")
    let earlier = try? JSONDecoder().decode(StageSettings.self, from: Data(#"{"splitOpensCursorDock": true}"#.utf8))
    expect(earlier?.splitFillPicker == .cursorDock, "The earlier Cursor Dock switch carries over")

    let area = CGSize(width: 1000, height: 1100)
    for count in [1, 2, 5, 12, 30] {
        let sizes = (0..<count).map { CGSize(width: 600 + CGFloat($0 % 4) * 300, height: 500 + CGFloat($0 % 3) * 250) }
        let rects = WindowOverviewLayout.frames(for: sizes, in: area)
        let inside = rects.allSatisfy { CGRect(origin: .zero, size: area).insetBy(dx: -0.5, dy: -0.5).contains($0) }
        let apart = rects.indices.allSatisfy { i in rects.indices.allSatisfy { $0 <= i || !rects[i].intersects(rects[$0]) } }
        expect(rects.count == count && inside && apart, "\(count) windows fit the open side without overlapping")
    }

    let dials = (0..<MechanicalSound.dialVariants).map { MechanicalSound.samples(MechanicalSound.dial(variant: $0), peak: 0.16) }
    let latch = MechanicalSound.samples(MechanicalSound.latch, peak: 0.3)
    func seconds(_ samples: [Double]) -> Double { Double(samples.count) / Double(MechanicalSound.sampleRate) }
    expect(
        dials.allSatisfy { seconds($0) < 0.07 && abs(($0.map(abs).max() ?? 0) - 0.16) < 0.001 && abs($0.last ?? 1) < 0.001 }
            && seconds(latch) < 0.25 && abs(latch.last ?? 1) < 0.001,
        "Lock sounds are short, end in silence and never exceed their level"
    )
    expect(
        dials.indices.allSatisfy { i in dials.indices.allSatisfy { $0 <= i || dials[$0] != dials[i] } }
            && dials[0] == MechanicalSound.samples(MechanicalSound.dial(variant: 0), peak: 0.16),
        "Dial clicks differ from one another, and each is the same every time"
    )
    let wav = MechanicalSound.wav(latch)
    expect(wav.count == 44 + latch.count * 2 && wav.prefix(4) == Data("RIFF".utf8), "Lock sounds are valid WAV data")

    // A config saved while single-window focus still existed must keep loading.
    let oldConfig = Data(#"{"hideInactiveStagedApps": true, "splitAutoFillEnabled": false}"#.utf8)
    expect(
        (try? JSONDecoder().decode(StageSettings.self, from: oldConfig))?.splitAutoFillEnabled == false,
        "Settings that still contain the removed single-window focus option load normally"
    )

    let previous = L10n.currentLanguage
    let notes = StageAppItem(bundleIdentifier: "com.apple.Notes", displayName: "备忘录", appPath: "/System/Applications/Notes.app")
    L10n.setLanguage(.zhHans)
    let zhName = notes.displayName
    L10n.setLanguage(.en)
    let enName = notes.displayName
    let saved = (try? JSONEncoder().encode(notes)).flatMap { try? JSONDecoder().decode(StageAppItem.self, from: $0) }
    let han = AppLanguage.allCases.map(\.label).joined().range(of: "\\p{Han}", options: .regularExpression)
    L10n.setLanguage(.zhHans)
    expect(
        zhName == "备忘录" && enName == "Notes" && saved?.displayName == "备忘录" && han == nil,
        "The English interface shows English app and language names, and saving keeps the original name"
    )
    L10n.setLanguage(previous)
}

// MARK: - 4-Edge Window Strip Geometry, Idle Monitor/Polling Gating & Secure Input Diagnostics

do {
    let screenVis = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let leftCapsule = CGRect(x: 8, y: 260, width: 64, height: 420)
    let rightCapsule = CGRect(x: 1440, y: 260, width: 64, height: 420)
    let topCapsule = CGRect(x: 500, y: 880, width: 512, height: 56)

    let leftStrip = AppWindowInspector.windowStripLayout(
        anchorIconCenterAppKit: CGPoint(x: 40, y: 470),
        capsuleFrameAppKit: leftCapsule,
        cardCount: 3,
        screenVisibleAppKit: screenVis,
        preferredEdge: .left
    )
    let rightStrip = AppWindowInspector.windowStripLayout(
        anchorIconCenterAppKit: CGPoint(x: 1472, y: 470),
        capsuleFrameAppKit: rightCapsule,
        cardCount: 3,
        screenVisibleAppKit: screenVis,
        preferredEdge: .right
    )
    let topStrip = AppWindowInspector.windowStripLayout(
        anchorIconCenterAppKit: CGPoint(x: 756, y: 908),
        capsuleFrameAppKit: topCapsule,
        cardCount: 3,
        screenVisibleAppKit: screenVis,
        preferredEdge: .top
    )

    let edgePlacementOK = leftStrip.placement == .trailing
        && leftStrip.visualFrame.minX > leftCapsule.maxX
        && rightStrip.placement == .leading
        && rightStrip.visualFrame.maxX < rightCapsule.minX
        && topStrip.placement == .below
        && topStrip.visualFrame.maxY < topCapsule.minY

    let leftAnchorRect = CGRect(x: 16, y: 446, width: 48, height: 48)
    let leftCorridorMid = CGPoint(x: (leftAnchorRect.maxX + leftStrip.visualFrame.minX) * 0.5, y: 470)
    let leftCorridorFarOutside = CGPoint(x: leftCorridorMid.x, y: 120)
    let ratioYCenter = AppWindowInspector.windowStripAnchorRatioY(anchorIconCenterY: leftStrip.visualFrame.midY, stripVisualFrame: leftStrip.visualFrame)
    let ratioYTopClamp = AppWindowInspector.windowStripAnchorRatioY(anchorIconCenterY: leftStrip.visualFrame.maxY + 20, stripVisualFrame: leftStrip.visualFrame)

    let horizontalCorridorOK = AppWindowInspector.isPointInSafeCorridor(
        point: leftCorridorMid,
        anchorIconRectAppKit: leftAnchorRect,
        stripVisualFrameAppKit: leftStrip.visualFrame,
        placement: .trailing
    ) && !AppWindowInspector.isPointInSafeCorridor(
        point: leftCorridorFarOutside,
        anchorIconRectAppKit: leftAnchorRect,
        stripVisualFrameAppKit: leftStrip.visualFrame,
        placement: .trailing
    ) && abs(ratioYCenter - 0.5) < 0.001 && ratioYTopClamp == 0.08

    let idleRadialOff = !StageCoordinator.shouldRunPeriodicRuntimePolling(
        dockShape: .radialOnly,
        isStageHidden: false,
        isCursorIslandVisible: false,
        isDisplayAsleep: false
    )
    let cursorIslandOpenOn = StageCoordinator.shouldRunPeriodicRuntimePolling(
        dockShape: .radialOnly,
        isStageHidden: false,
        isCursorIslandVisible: true,
        isDisplayAsleep: false
    )
    let edgeIslandOn = StageCoordinator.shouldRunPeriodicRuntimePolling(
        dockShape: .dynamicIsland,
        isStageHidden: false,
        isCursorIslandVisible: false,
        isDisplayAsleep: false
    )
    let asleepOff = !StageCoordinator.shouldRunPeriodicRuntimePolling(
        dockShape: .dynamicIsland,
        isStageHidden: false,
        isCursorIslandVisible: true,
        isDisplayAsleep: true
    )
    let monitorsOffRadial = !StageCoordinator.shouldAttachEdgeIslandMouseMonitors(
        dockShape: .radialOnly,
        isStageHidden: false,
        isDisplayAsleep: false
    )
    let monitorsOffHidden = !StageCoordinator.shouldAttachEdgeIslandMouseMonitors(
        dockShape: .dynamicIsland,
        isStageHidden: true,
        isDisplayAsleep: false
    )
    let monitorsOnEdge = StageCoordinator.shouldAttachEdgeIslandMouseMonitors(
        dockShape: .dynamicIsland,
        isStageHidden: false,
        isDisplayAsleep: false
    )

    let secureSnap = DiagnosticSnapshot(
        appVersion: "0.1.0-beta.7 (50)",
        macOSVersion: "Version 15.2",
        isAccessibilityTrusted: true,
        isSecureEventInputActive: true,
        isLoopEventTapActive: true,
        isSnapEventTapActive: true,
        dockShape: .radialOnly,
        cursorIslandEnabled: true,
        excludedAppsCount: 0,
        screenSummaries: [],
        recentEvents: []
    )
    let secureText = DiagnosticReportBuilder.buildPlainText(from: secureSnap)
    let secureDiagOK = secureText.contains("Secure Event Input: Active") && !secureText.contains("·")

    expect(
        edgePlacementOK && horizontalCorridorOK
            && idleRadialOff && cursorIslandOpenOn && edgeIslandOn && asleepOff
            && monitorsOffRadial && monitorsOffHidden && monitorsOnEdge
            && secureDiagOK,
        "4-edge window strip placement & corridors, idle/sleep monitor gating, and Secure Event Input diagnostics work cleanly"
    )
}

// Plan A: Multi-monitor seam protection & two-tier physical edge dwell timing
do {
    let scrPrimary = DisplayGeometry.ScreenInfo(
        id: "plan-a-primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944),
        primaryHeight: 982
    )
    let scrLeft = DisplayGeometry.ScreenInfo(
        id: "plan-a-left",
        frameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1055),
        primaryHeight: 982
    )
    let all = [scrPrimary, scrLeft]

    let adjPrimaryLeft = DisplayGeometry.screenEdgeHasAdjacentDisplay(isLeftEdge: true, on: scrPrimary, allScreens: all)
    let adjPrimaryRight = DisplayGeometry.screenEdgeHasAdjacentDisplay(isLeftEdge: false, on: scrPrimary, allScreens: all)
    let adjLeftRight = DisplayGeometry.screenEdgeHasAdjacentDisplay(isLeftEdge: false, on: scrLeft, allScreens: all)
    let adjLeftOuter = DisplayGeometry.screenEdgeHasAdjacentDisplay(isLeftEdge: true, on: scrLeft, allScreens: all)
    let adjacencyOK = adjPrimaryLeft && !adjPrimaryRight && adjLeftRight && !adjLeftOuter

    let centerStart = CGPoint(x: 600, y: 400)
    let outerBezelDelay = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.maxX - 2, y: 400),
        dragStartQuartz: centerStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .rightHalf
    )
    let nearComfortDelay = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.maxX - 36, y: 400),
        dragStartQuartz: centerStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .rightHalf
    )
    let sharedSeamDelay = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.minX + 12, y: 400),
        dragStartQuartz: centerStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .leftHalf
    )
    let nearEdgeStart = CGPoint(x: scrPrimary.frameQuartz.maxX - 30, y: 400)
    let nearEdgeInward = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.maxX - 38, y: 400),
        dragStartQuartz: nearEdgeStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .rightHalf
    )
    let nearEdgeOutwardPush = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.maxX - 22, y: 400),
        dragStartQuartz: nearEdgeStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .rightHalf
    )
    let nearEdgeBezelPush = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: scrPrimary.frameQuartz.maxX - 2, y: 400),
        dragStartQuartz: nearEdgeStart,
        on: scrPrimary,
        allScreens: all,
        edgeZone: .rightHalf
    )

    let timingOK = (
        outerBezelDelay == 0.035
            && nearComfortDelay == 0.055
            && sharedSeamDelay == 0.18
            && nearEdgeInward == nil
            && nearEdgeOutwardPush == 0.055
            && nearEdgeBezelPush == 0.035
    )

    expect(
        adjacencyOK && timingOK,
        "Edge snap bezel fast trigger (35ms), near-edge comfort band (55ms), multi-monitor seam dwell (180ms), and drag-away guard work cleanly"
    )
}

// 200pt default Cursor-Only edge snap & compact 46x46 / 104x46 icon-only Island action orb placement
do {
    let scr = DisplayGeometry.ScreenInfo(
        id: "edge-200-primary",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944),
        primaryHeight: 982
    )
    let vis = scr.visibleFrameQuartz

    let hit185 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 185, y: vis.midY), on: scr) == .leftHalf
    let miss220 = DisplayGeometry.windowDragEdgeSnapZone(atQuartzPoint: CGPoint(x: vis.minX + 220, y: vis.midY), on: scr) == nil
    let comfort185Delay = DisplayGeometry.windowDragEdgeSnapTriggerDelay(
        atQuartzPoint: CGPoint(x: vis.minX + 185, y: vis.midY),
        dragStartQuartz: CGPoint(x: vis.midX, y: vis.midY),
        on: scr,
        allScreens: [scr],
        edgeZone: .leftHalf
    ) == 0.055

    let islandFrame = CGRect(x: 500, y: 860, width: 512, height: 60)
    let singleOrb = DisplayGeometry.islandUnpinZoneRectAppKit(
        forIslandFrameAppKit: islandFrame,
        edge: .top,
        screen: scr
    )
    let dualOrbs = DisplayGeometry.islandUnpinZoneRectAppKit(
        forIslandFrameAppKit: islandFrame,
        edge: .top,
        screen: scr,
        zoneSize: CGSize(width: 104, height: 46)
    )
    let orbsOK = singleOrb.size == CGSize(width: 46, height: 46)
        && dualOrbs.size == CGSize(width: 104, height: 46)
        && abs(singleOrb.midX - islandFrame.midX) <= 1
        && abs(dualOrbs.midX - islandFrame.midX) <= 1
        && scr.visibleFrameAppKit.contains(singleOrb)
        && scr.visibleFrameAppKit.contains(dualOrbs)

    expect(
        hit185 && miss220 && comfort185Delay && orbsOK,
        "200pt default Cursor-Only edge snap and compact 46x46 / 104x46 icon-only Island action orbs behave cleanly"
    )
}

// 10d. Split fills bring the chosen window here, whichever window or app was chosen
do {
    let vis = CGRect(x: 0, y: 30, width: 1600, height: 900)
    func snap(_ number: CGWindowID, _ pid: pid_t, _ rect: CGRect) -> AXWindowController.OnScreenWindowSnapshot {
        .init(windowNumber: number, pid: pid, layer: 0, frameQuartz: rect)
    }
    let left = snap(1, 10, CGRect(x: 0, y: 30, width: 800, height: 900))
    let right = snap(2, 20, CGRect(x: 800, y: 30, width: 800, height: 900))
    let floating = snap(3, 10, CGRect(x: 850, y: 60, width: 700, height: 840))
    let full = snap(4, 40, vis)
    func slot(_ number: CGWindowID, _ windows: [AXWindowController.OnScreenWindowSnapshot]) -> CGRect? {
        AXWindowController.resolveOpenSlot(forWindow: number, in: windows, visibleFrameQuartz: vis, excludingPID: 999)?.fillFrameQuartz
    }

    expect(slot(77, [left]) == right.frameQuartz, "A window on another desktop fills the open half")
    expect(slot(3, [floating, left]) == right.frameQuartz, "A second window of the split app itself fills the open half")
    expect(slot(1, [left]) == nil && slot(1, [left, right]) == nil, "Choosing the split's own window does not move it")
    expect(slot(1, [left, snap(5, 50, right.frameQuartz.offsetBy(dx: 0, dy: 0)), full]) == nil, "A complete split has no open half")
    expect(slot(77, [left, right]) == nil, "A third window does not replace half of a complete split")
    expect(slot(4, [full, left]) == nil, "A window already covering the split stays as it is")
    expect(slot(4, [left, full]) == right.frameQuartz, "A window behind the split fills the open half")

    let open = AXWindowController.resolveOpenComplementarySlot(
        in: [left, snap(6, 60, floating.frameQuartz)], visibleFrameQuartz: vis, excludingPID: 999, targetAppPID: 60
    )
    expect(open?.fillFrameQuartz == right.frameQuartz, "An app floating over the open half can still fill it")

    typealias Traits = AXWindowController.FillWindowTraits
    let elsewhere = Traits(isFocused: true, area: 900)
    let otherScreen = Traits(isOnVisibleSpace: true, area: 500)
    let here = Traits(isOnVisibleSpace: true, isOnTargetScreen: true, area: 100)
    let fullScreen = Traits(isFullScreen: true, isOnVisibleSpace: true, isFocused: true, area: 999)
    expect(AXWindowController.bestFillWindowIndex([elsewhere, otherScreen, here, fullScreen]) == 2, "The window already here is used first")
    expect(AXWindowController.bestFillWindowIndex([fullScreen, elsewhere]) == 1, "A window on another desktop is used before a full-screen one")
    expect(AXWindowController.bestFillWindowIndex([fullScreen]) == 0 && AXWindowController.bestFillWindowIndex([]) == nil, "A lone full-screen window is still used")
}

// 10e. Running state follows the process
do {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["30"]
    try? process.run()
    let pid = process.processIdentifier
    let alive = AXWindowController.isProcessAlive(pid, bundlePath: "/bin")
    let otherApp = AXWindowController.isProcessAlive(pid, bundlePath: "/Applications/Other.app")
    process.terminate()
    process.waitUntilExit()
    expect(alive && !otherApp, "A live process counts as running only for its own app")
    expect(!AXWindowController.isProcessAlive(pid, bundlePath: "/bin"), "An app counts as quit once its process is gone")
}

// 11. Windows fanned out beyond the ring
do {
    typealias Arc = RingWindowArcLayout
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 950)
    let middle = CGPoint(x: 756, y: 475)
    var clean = true, inside = true, clears = true, readable = true
    for count in 1...Arc.maxCards {
        for degrees in stride(from: CGFloat(-180), to: 180, by: 15) {
            let angle = degrees * .pi / 180
            guard let fan = Arc.placement(count: count, center: middle, innerRadius: 160, towards: angle, within: bounds) else { clean = false; continue }
            clean = clean && fan.frames.count == count
            for (i, a) in fan.frames.enumerated() {
                inside = inside && bounds.contains(a)
                let near = CGPoint(x: min(max(middle.x, a.minX), a.maxX), y: min(max(middle.y, a.minY), a.maxY))
                clears = clears && hypot(near.x - middle.x, near.y - middle.y) >= 160
                for b in fan.frames[(i + 1)...] where a.intersects(b) { clean = false }
                let hit = Arc.cardIndex(at: CGPoint(x: a.midX, y: a.midY), center: middle, placement: fan)
                clean = clean && hit == i
            }
        }
    }
    let top = Arc.placement(count: 3, center: middle, innerRadius: 160, towards: -.pi / 2, within: bounds)!.frames
    let bottom = Arc.placement(count: 3, center: middle, innerRadius: 160, towards: .pi / 2, within: bounds)!.frames
    let left = Arc.placement(count: 3, center: middle, innerRadius: 160, towards: .pi, within: bounds)!.frames
    readable = top[0].midX < top[2].midX && bottom[0].midX < bottom[2].midX && left[0].midY > left[2].midY
        && top[1].midY > middle.y && bottom[1].midY < middle.y
    expect(clean && inside, "Window cards never overlap, stay on screen and can each be reached")
    expect(clears, "Window cards never cover the app icons")
    expect(readable, "Window cards read left to right and top to bottom on every side of the ring")

    let corner = CGPoint(x: 1512 - 200, y: 950 - 200)
    let cornered = Arc.placement(count: 4, center: corner, innerRadius: 160, towards: -.pi / 4, within: bounds)!
    expect(cornered.frames.allSatisfy(bounds.contains), "In a corner the cards move round the ring instead of leaving the screen")

    let fan = Arc.placement(count: 2, center: middle, innerRadius: 160, towards: 0, within: bounds)!
    expect(
        Arc.cardIndex(at: CGPoint(x: middle.x + 120, y: middle.y), center: middle, placement: fan) == nil
            && Arc.cardIndex(at: CGPoint(x: middle.x - 220, y: middle.y), center: middle, placement: fan) == nil
            && Arc.cardIndex(at: CGPoint(x: middle.x + 168, y: middle.y + 20), center: middle, placement: fan) == 0,
        "Pulling back to the ring or over to another app lets go of the windows"
    )
}

// 12. A Dock dropped anywhere
do {
    let screen = DisplayGeometry.ScreenInfo(
        id: "main", frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 944), primaryHeight: 982, safeAreaTop: 38
    )
    let vis = screen.visibleFrameQuartz
    var settings = StageSettings()
    settings.dockShape = .dynamicIsland
    func frame(_ expanded: Bool) -> CGRect {
        DisplayGeometry.dynamicIslandFramesQuartz(on: screen, settings: settings, expanded: expanded, desiredExpandedWidth: 620).island
    }
    let capsule = DisplayGeometry.floatingIslandSize

    var stays = true, grows = true, inside = true
    for x in stride(from: vis.minX + 30, through: vis.maxX - 30 - capsule.width, by: 97) {
        for y in stride(from: vis.minY + 30, through: vis.maxY - 30 - capsule.height, by: 61) {
            let dropped = CGRect(origin: CGPoint(x: x, y: y), size: capsule)
            let drop = DisplayGeometry.islandDrop(of: dropped, pointer: CGPoint(x: dropped.midX, y: dropped.midY), on: screen, from: .top)
            settings.islandPosition = drop.edge
            settings.islandPlacement = drop.placement
            let small = frame(false), big = frame(true)
            stays = stays && drop.placement?.floats == true && abs(small.minX - x) <= 1 && abs(small.minY - y) <= 1
            grows = grows && big.insetBy(dx: -1, dy: -1).contains(small)
            inside = inside && vis.contains(big)
        }
    }
    expect(stays, "A Dock dropped in the open shrinks to a capsule exactly where it was left")
    expect(grows && inside, "The capsule opens around itself and never past the screen, wherever it is")

    let restored = try? JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(settings))
    expect(restored?.islandPlacement == settings.islandPlacement && restored?.islandFloats == true, "The Dock's spot is remembered")

    func drop(_ x: CGFloat, _ y: CGFloat, from edge: DockEdgePosition = .top) -> (edge: DockEdgePosition, placement: IslandPlacement?) {
        DisplayGeometry.islandDrop(
            of: CGRect(x: x - capsule.width / 2, y: y - capsule.height / 2, width: capsule.width, height: capsule.height),
            pointer: CGPoint(x: x, y: y), on: screen, from: edge
        )
    }
    expect(
        drop(300, vis.maxY - 8).edge == .bottom && drop(300, vis.maxY - 8).placement?.floats == false
            && drop(vis.midX + 20, vis.maxY - 8).placement == nil
            && drop(6, 500).edge == .left && drop(vis.maxX - 6, 300).edge == .right
            && drop(700, vis.minY + 4).edge == .top && drop(700, vis.minY + 4).placement == nil,
        "Edges still catch the Dock, off center too, and the notch keeps it in the middle"
    )
    expect(drop(300, vis.maxY - 80).placement?.floats == true && drop(90, 500).placement?.floats == true, "Near an edge is not on it")

    // The open Dock stops at the side of the screen, the hand goes on.
    let wide = CGRect(x: vis.maxX - 620, y: 400, width: 620, height: 60)
    let cornered = DisplayGeometry.islandDrop(of: wide, pointer: CGPoint(x: vis.maxX - 60, y: 430), on: screen, from: .top)
    settings.islandPosition = cornered.edge
    settings.islandPlacement = cornered.placement
    expect(
        cornered.placement?.floats == true && abs(frame(false).maxX - (vis.maxX - 8)) <= 1 && abs(frame(false).minY - 400) <= 1
            && abs(frame(true).maxX - vis.maxX) <= 9,
        "An open Dock pushed against the side shrinks into the corner, under the hand"
    )

    settings.islandPosition = .top
    settings.islandPlacement = .defaultFloating
    let free = settings.islandCoversMenuBar
    settings.islandPlacement = nil
    expect(!free && settings.islandCoversMenuBar, "Only a Dock attached to the top may cover the menu bar")
}

// 13. Scrolling on the ring keeps its app
do {
    var lock = RingScrollLock()
    let start = CGPoint(x: 400, y: 400)
    let free = !lock.holds(pointer: start, now: 0)
    lock.scrolled(at: start, now: 1)
    let drift = (1...10).allSatisfy { lock.holds(pointer: CGPoint(x: 400 + CGFloat($0) * 6, y: 400), now: 1 + Double($0) * 0.02) }
    let settled = lock.holds(pointer: CGPoint(x: 466, y: 400), now: 1.8)
    let moved = !lock.holds(pointer: CGPoint(x: 490, y: 400), now: 1.9) && !lock.isLocked
    expect(free && drift && settled && moved, "Two fingers cannot drag the ring to another app, moving on afterwards can")
}

// 13b. Swiping on the ring
do {
    func target(_ aim: CGVector) -> RadialLayoutTarget {
        DisplayGeometry.loopSplitTarget(from: .zero, to: CGPoint(x: aim.dx * 44, y: aim.dy * 44), deadzoneRadius: 22).target
    }
    /// Swipes in steps of 4 points and lists the places it goes through.
    func places(_ swipe: inout RingSwipe, right: CGFloat, up: CGFloat, steps: Int) -> [RadialLayoutTarget] {
        var seen: [RadialLayoutTarget] = []
        for _ in 0..<steps {
            guard case .aim(let aim) = swipe.moved(right: right, up: up, canAim: true, canResize: true) else { continue }
            if seen.last != target(aim) { seen.append(target(aim)) }
        }
        return seen
    }
    var swipe = RingSwipe()
    let sideways = places(&swipe, right: 4, up: 1, steps: 6)
    let upwards = places(&swipe, right: 0, up: 4, steps: 30)
    expect(sideways == [.rightHalf] && upwards == [.rightHalf, .topRightQuarter, .topHalf] && !swipe.isResizing,
           "Setting off sideways and turning up reaches the top half without resizing")
    let down = places(&swipe, right: 0, up: -4, steps: 40)
    expect(down.contains(.maximize) && down.last == .bottomHalf, "The same swipe goes on through the middle to the bottom half")

    var left = RingSwipe()
    expect(places(&left, right: -4, up: 0, steps: 5) == [.leftHalf], "Swiping left picks the left half")

    var vertical = RingSwipe()
    let first = vertical.moved(right: 1, up: 6, canAim: true, canResize: true)
    let second = vertical.moved(right: 1, up: 6, canAim: true, canResize: true)
    let later = vertical.moved(right: 30, up: 2, canAim: true, canResize: true)
    expect(first == .wait && second == .resize(12) && later == .resize(-30), "Setting off up or down only ever resizes")

    var onlyResize = RingSwipe(), neither = RingSwipe()
    expect(onlyResize.moved(right: 0, up: 2, canAim: false, canResize: true) == .resize(2)
           && neither.moved(right: 0, up: 40, canAim: true, canResize: false) == .wait, "Each gesture can be off on its own")

    var tracker = ThreeFingerTracker()
    func hand(_ x: CGFloat, _ n: Int = 3) -> [CGPoint] { (0..<n).map { CGPoint(x: x + CGFloat($0) * 0.1, y: 0.5) } }
    let two = tracker.frame(hand(0.1, 2)) == nil && tracker.frame(hand(0.2, 2)) == nil
    let landing = tracker.frame(hand(0.2)) == nil
    let begin = tracker.frame(hand(0.21)), go = tracker.frame(hand(0.22))
    // A finger that comes off for a moment neither jumps nor starts over.
    let slip = tracker.frame(hand(0.3, 2)) == nil && tracker.frame(hand(0.4)) == nil
    let resumed = tracker.frame(hand(0.41))
    _ = tracker.frame([]); _ = tracker.frame(hand(0.2))
    let again = tracker.frame(hand(0.21))
    expect(two && landing && slip && begin?.began == true && abs((begin?.right ?? 0) - 9) < 0.01 && go?.began == false
           && resumed?.began == false && abs((resumed?.right ?? 0) - 9) < 0.01 && again?.began == true,
           "Only three fingers count, and one trip stays one swipe")

    var settings = StageSettings()
    let defaults = settings.ringSplitSwipe == .two && settings.ringResizeSwipe == .two && !settings.usesThreeFingersOnRing
    settings.ringSplitSwipe = .three
    settings.ringResizeSwipe = .off
    let saved = try JSONDecoder().decode(StageSettings.self, from: JSONEncoder().encode(settings))
    let old = try JSONDecoder().decode(StageSettings.self, from: Data(#"{"ringScrollResizeEnabled": false, "ringSplitSwipe": "five"}"#.utf8))
    expect(defaults && saved.ringSplitSwipe == .three && saved.ringResizeSwipe == .off && saved.usesThreeFingersOnRing
           && old.ringResizeSwipe == .off && old.ringSplitSwipe == .two, "Ring gestures start with two fingers and are remembered")
}

// 14. The quit key on a Dock that is always there
do {
    typealias Key = EdgeDockQuitKey
    let mail = Key.Target(bundleID: "mail", windowID: nil), notes = Key.Target(bundleID: "notes", windowID: nil)
    var key = Key()
    key.update(target: mail, pointer: CGPoint(x: 1, y: 1), now: 10)
    let pointing = key.armedTarget(now: 11) == mail
    key.update(target: mail, pointer: CGPoint(x: 1, y: 1), now: 12)
    let resting = key.armedTarget(now: 13) == nil
    key.update(target: mail, pointer: CGPoint(x: 2, y: 1), now: 14)
    key.interrupt()
    key.update(target: mail, pointer: CGPoint(x: 3, y: 1), now: 14.1)
    let typing = key.armedTarget(now: 14.2) == nil
    key.update(target: notes, pointer: CGPoint(x: 40, y: 1), now: 14.3)
    let next = key.armedTarget(now: 14.4) == notes
    key.update(target: nil, pointer: CGPoint(x: 90, y: 90), now: 14.5)
    expect(pointing && next && key.armedTarget(now: 14.6) == nil, "The quit key follows the pointer from app to app")
    expect(resting && typing, "A pointer left on the Dock never turns typing into quitting")
}

// 15. A split can bring a window here even on a single display.
do {
    let slot = CGRect(x: 756, y: 33, width: 756, height: 949)
    let fits = AXWindowController.occupiesSplitSlot
    expect(fits(slot, slot) && fits(slot.insetBy(dx: -25, dy: 0), slot), "Split landing accepts a small app size adjustment")
    expect(!fits(slot.offsetBy(dx: -756, dy: 0), slot) && !fits(slot.insetBy(dx: -378, dy: 0), slot)
           && !fits(.zero, slot), "A missed slot, a covering window and a missing frame do not count as split fills")
    let can = AXWindowController.canShowOnThisDesktop
    expect(can(false, false, 1, true), "A remote window can preview a split on one display with Space transfer")
    expect(!can(false, false, 1, false), "A single display without Space transfer cannot promise a remote split")
    expect(can(true, false, 1, false) && can(false, true, 1, false) && can(false, false, 2, false),
           "Local, minimized and cross-display split previews remain available")
}

print("\nResults: \(passed) passed, \(failed) failed.")
if failed > 0 {
    exit(1)
}
