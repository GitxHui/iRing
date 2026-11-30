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

    // Magnetic 4-edge normalized distance snap (standard + ultrawide + secondary display)
    let ultrawide = DisplayGeometry.ScreenInfo(
        id: "ultrawide",
        frameAppKit: CGRect(x: 0, y: 0, width: 3440, height: 1440),
        visibleFrameAppKit: CGRect(x: 0, y: 60, width: 3440, height: 1355),
        primaryHeight: 1440
    )
    expect(
        DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: 1720, y: 80), on: ultrawide) == .top
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: 1720, y: 1320), on: ultrawide) == .bottom
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: 180, y: 400), on: ultrawide) == .left
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: 3260, y: 400), on: ultrawide) == .right,
        "nearestEdge snaps cleanly to top/bottom/left/right without ultrawide bias"
    )
    expect(
        DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: -1460, y: 450), on: scrSecondary) == .left
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: -60, y: 450), on: scrSecondary) == .right
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: -756, y: 50), on: scrSecondary) == .top
            && DisplayGeometry.nearestEdge(forQuartzPoint: CGPoint(x: -756, y: 940), on: scrSecondary) == .bottom,
        "nearestEdge handles negative-X secondary display coordinates accurately"
    )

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
    settings.hideInactiveStagedApps = true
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
    settings.radialStyle = .squircle
    settings.radialTheme = .appleGlass
    settings.radialThickness = 22
    settings.radialCornerRatio = 0.52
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
    expect(decoded.outerMargin == 8 && decoded.hideInactiveStagedApps == false, "Legacy config keeps default outerMargin & hideInactiveStagedApps")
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
    expect(freshDefaults.dockShape == .dynamicIsland, "Default dockShape is Dynamic Island")
    expect(freshDefaults.followActiveScreen == false, "Default followActiveScreen is false (explicit drag to move Dock across screens)")
    expect(freshDefaults.radialTrigger == .middleClickDrag, "Default radialTrigger is middleClickDrag")
    expect(freshDefaults.radialRingDiameter == 300 && freshDefaults.radialIconSize == 46 && freshDefaults.radialThickness == 32 && freshDefaults.radialParticleEffects == true, "Upgraded 300pt/46pt/32pt radial ring, logo size & particle defaults")
    expect(freshDefaults.radialStyle == .classicTahoe && LoopRadialStyle.allCases.count == 5, "5 curated Loop radial styles available with classicTahoe default")
    expect(freshDefaults.radialTheme == .ocean && LoopAccentTheme.allCases.count == 9 && LoopAccentTheme.allCases.contains(.adaptiveApp) && LoopAccentTheme.allCases.contains(.appleGlass) && LoopAccentTheme.allCases.contains(.custom), "9 ring color themes available including adaptiveApp, appleGlass and custom with ocean default")
    expect(LoopRadialStyle.squircle.defaultCornerRatio < 0.7 && LoopRadialStyle.classicTahoe.defaultCornerRatio == 1.0, "Squircle vs circle corner curvature presets")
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
    expect(AnimationSpeedPreset.allCases == [.instant, .fast, .smooth, .relaxed], "AnimationSpeedPreset exposes 4 stops in order")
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
            && freshDefaults.animationSpeed == .fast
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
            && minimalDecoded.animationSpeed == .fast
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
        LoopParticleStyle.allCases.count == 9
            && LoopParticleStyle.vortexMagic.isVortexStyle
            && LoopParticleStyle.vortexFireworks.isVortexStyle
            && LoopParticleStyle.vortexSpark.isVortexStyle
            && !LoopParticleStyle.sparkBurst.isVortexStyle
            && freshDefaults.effectiveParticleStyle == .sparkBurst
            && minimalDecoded.effectiveParticleStyle == .sparkBurst,
        "LoopParticleStyle offers off + 5 Canvas + 3 Vortex presets with sparkBurst default"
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

    // Per-display fail-safe hiding under hideInactiveStagedApps
    let mainScreenInfo = DisplayGeometry.ScreenInfo(
        id: "main",
        frameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrameAppKit: CGRect(x: 0, y: 0, width: 1512, height: 950),
        primaryHeight: 982
    )
    let extScreenInfo = DisplayGeometry.ScreenInfo(
        id: "ext",
        frameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        visibleFrameAppKit: CGRect(x: -1920, y: 0, width: 1920, height: 1055),
        primaryHeight: 982
    )
    let mainWinRect = CGRect(x: 100, y: 80, width: 1200, height: 800)
    let extWinRect = CGRect(x: -1600, y: 40, width: 1200, height: 800)
    expect(
        DisplayGeometry.shouldHideAppOnScreenSwitch(
            appWindowFramesQuartz: [],
            targetScreenID: "main",
            screens: [mainScreenInfo]
        ) == true
            && DisplayGeometry.shouldHideAppOnScreenSwitch(
                appWindowFramesQuartz: [mainWinRect],
                targetScreenID: "main",
                screens: [mainScreenInfo, extScreenInfo]
            ) == true
            && DisplayGeometry.shouldHideAppOnScreenSwitch(
                appWindowFramesQuartz: [extWinRect],
                targetScreenID: "main",
                screens: [mainScreenInfo, extScreenInfo]
            ) == false
            && DisplayGeometry.shouldHideAppOnScreenSwitch(
                appWindowFramesQuartz: [mainWinRect, extWinRect],
                targetScreenID: "main",
                screens: [mainScreenInfo, extScreenInfo]
            ) == false
            && DisplayGeometry.shouldHideAppOnScreenSwitch(
                appWindowFramesQuartz: [],
                targetScreenID: "main",
                screens: [mainScreenInfo, extScreenInfo]
            ) == false,
        "shouldHideAppOnScreenSwitch protects secondary-screen & multi-window apps on dual displays"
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
        enDockLabel == "Dynamic Island"
            && enSplitLabel == "Left Half 1/2"
            && zhDockLabel == "灵动岛"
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

    // Multi-display safe target screen resolution when hiding other apps
    expect(
        DisplayGeometry.effectiveHideTargetScreenID(
            explicitScreenID: "ext",
            targetAppLiveScreenID: "main",
            dockScreenID: "main",
            screenCount: 2
        ) == "ext"
            && DisplayGeometry.effectiveHideTargetScreenID(
                explicitScreenID: nil,
                targetAppLiveScreenID: "ext",
                dockScreenID: "main",
                screenCount: 2
            ) == "ext"
            && DisplayGeometry.effectiveHideTargetScreenID(
                explicitScreenID: nil,
                targetAppLiveScreenID: nil,
                dockScreenID: "main",
                screenCount: 2
            ) == nil
            && DisplayGeometry.effectiveHideTargetScreenID(
                explicitScreenID: nil,
                targetAppLiveScreenID: nil,
                dockScreenID: "main",
                screenCount: 1
            ) == "main",
        "effectiveHideTargetScreenID never guesses dock screen on multi-display when target screen is unknown"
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
        motionPresetSettings.radialParticleStyle == .sparkBurst
            && motionPresetSettings.radialParticleEffects
            && motionPresetSettings.magnificationScale == 1.42
            && motionPresetSettings.animateOpeningApps
            && motionPresetSettings.appearAnimationStyle == .roll
            && motionPresetSettings.smoothWindowTransitions
            && motionPresetSettings.cursorIslandSoundEffects
            && motionPresetSettings.animationSpeed == .fast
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
            && zhAdaptiveLabel == "颜色自适应（跟随应用）"
            && enAdaptiveLabel == "Adaptive (Follow App)"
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
    let migratedRunningAll = try JSONDecoder().decode(StageSettings.self, from: legacyRunningAllJSON)
    let migratedPinnedRunning = try JSONDecoder().decode(StageSettings.self, from: legacyPinnedRunningJSON)
    let minimalContent = try JSONDecoder().decode(StageSettings.self, from: "{}".data(using: .utf8)!)
    expect(
        migratedRunningAll.radialAppContent == .runningAll
            && migratedPinnedRunning.radialAppContent == .pinnedRunning
            && minimalContent.radialAppContent == .pinnedAll,
        "Legacy radialAppSource / showInactiveAppsInRing migrate cleanly to RadialAppContentMode"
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
    let radialRunningAll = StageSettings.composeRadialApps(
        pinnedApps: pinnedPool,
        ringAppOrder: customRingOrder,
        runningRegularApps: runningPool,
        runningBundleIDs: runningIDSet,
        ignoredRunningBundleIDs: ignoredSet,
        contentMode: .runningAll,
        orderMode: .addedOrder,
        maxAppCount: 6,
        lastUsedTimestamps: mruTimes
    )
    expect(
        radialPinnedAll.map(\.bundleIdentifier) == ["com.app.ring2", "com.app.ring", "com.app.both"]
            && radialPinnedRunning.map(\.bundleIdentifier) == ["com.app.ring", "com.app.both"]
            && radialRunningAll.map(\.bundleIdentifier) == ["com.app.trans2", "com.app.ring", "com.app.trans1", "com.app.both"],
        "StageSettings.composeRadialApps enforces independent ringAppOrder across pinnedAll, pinnedRunning & spatial runningAll MRU modes"
    )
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

print("\nResults: \(passed) passed, \(failed) failed.")
if failed > 0 {
    exit(1)
}
