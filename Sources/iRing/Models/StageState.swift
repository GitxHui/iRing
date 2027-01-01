import AppKit
import CoreGraphics
import Foundation

public struct CodableRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(_ rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct CodablePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ point: CGPoint) {
        self.x = point.x
        self.y = point.y
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

public enum DockShapeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case dynamicIsland = "dynamic_island"
    case radialOnly = "radial_only"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dynamicIsland: return L10n.t("边缘 Dock", "Edge Dock")
        case .radialOnly: return L10n.t("光标 Dock 与快捷圆环", "Cursor Dock & Loop")
        }
    }

    public var nextShape: DockShapeMode {
        switch self {
        case .dynamicIsland: return .radialOnly
        case .radialOnly: return .dynamicIsland
        }
    }

    public var iconName: String {
        switch self {
        case .dynamicIsland: return "capsule.tophalf.filled"
        case .radialOnly: return "circle.dashed"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "radial_only":
            self = .radialOnly
        default:
            self = .dynamicIsland
        }
    }
}

public enum DynamicIslandTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case obsidian = "obsidian"
    case appleGlass = "apple_glass"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .obsidian: return L10n.t("曜石黑", "Obsidian")
        case .appleGlass: return L10n.t("液态玻璃", "Liquid Glass")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = (raw == "apple_glass") ? .appleGlass : .obsidian
    }
}

public enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .light: return L10n.t("浅色", "Light")
        case .dark: return L10n.t("夜间", "Dark")
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppAppearanceMode(rawValue: raw) ?? .system
    }
}

public enum RadialAppOrderMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case addedOrder = "added_order"
    case frequentFirst = "frequent_first"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .addedOrder: return L10n.t("固定顺序", "Fixed Order")
        case .frequentFirst: return L10n.t("最近常用", "Most Used")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = (raw == "frequent_first") ? .frequentFirst : .addedOrder
    }
}

/// Controls what apps appear on the Dynamic Island.
public enum AppListSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case pinnedOnly = "pinned_only"
    case pinnedAndRunning = "pinned_and_running"
    case runningOnly = "running_only"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .pinnedOnly: return L10n.t("仅固定", "Pinned Only")
        case .pinnedAndRunning: return L10n.t("固定和运行中", "Pinned + Live")
        case .runningOnly: return L10n.t("仅运行中", "Running Only")
        }
    }

    public var detail: String {
        switch self {
        case .pinnedOnly:
            return L10n.t("仅显示固定的应用。", "Shows only your pinned apps in fixed order.")
        case .pinnedAndRunning:
            return L10n.t("固定的应用在左，临时运行的应用在右。", "Keeps pinned apps in fixed order on the left, with temporary live apps after a divider.")
        case .runningOnly:
            return L10n.t("仅显示当前正在运行的应用，打开即出现、退出即消失。", "Shows only currently running apps; they appear on launch and vanish on quit.")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppListSourceMode(rawValue: raw) ?? .pinnedAndRunning
    }
}

/// Controls which tier of apps appears in the Loop Radial Ring.
/// Mutually exclusive app zones decoupled from the macOS Dock (based on pinned list + running state).
public enum DockAppZone: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case pinnedStopped = "pinned_stopped"
    case pinnedRunning = "pinned_running"
    case transientRunning = "transient_running"
    case customEdge = "custom_edge"

    public var id: String { rawValue }

    public var title: String {
        L10n.t(
            {
                switch self {
                case .pinnedStopped: return "未运行的固定应用"
                case .pinnedRunning: return "运行中的固定应用"
                case .transientRunning: return "临时运行应用"
                case .customEdge: return "自定义应用"
                }
            }(),
            {
                switch self {
                case .pinnedStopped: return "Pinned (Not Running)"
                case .pinnedRunning: return "Pinned (Running)"
                case .transientRunning: return "Temporary Running"
                case .customEdge: return "Custom Edge Apps"
                }
            }()
        )
    }

    public var shortTitle: String {
        L10n.t(
            {
                switch self {
                case .pinnedStopped: return "固定 · 未运行"
                case .pinnedRunning: return "固定 · 运行中"
                case .transientRunning: return "临时运行"
                case .customEdge: return "自定义"
                }
            }(),
            {
                switch self {
                case .pinnedStopped: return "Pinned Stopped"
                case .pinnedRunning: return "Pinned Running"
                case .transientRunning: return "Transient"
                case .customEdge: return "Custom"
                }
            }()
        )
    }

    public var summary: String {
        L10n.t(
            {
                switch self {
                case .pinnedStopped: return "已固定，尚未启动"
                case .pinnedRunning: return "已固定，正在运行"
                case .transientRunning: return "正在运行，未固定"
                case .customEdge: return "按自定义顺序固定的应用"
                }
            }(),
            {
                switch self {
                case .pinnedStopped: return "Pinned apps that are not currently running"
                case .pinnedRunning: return "Pinned apps that are currently running"
                case .transientRunning: return "Running apps outside your pinned list"
                case .customEdge: return "Apps in your custom order"
                }
            }()
        )
    }

    public var symbolName: String {
        switch self {
        case .pinnedStopped: return "pin.slash"
        case .pinnedRunning: return "pin.fill"
        case .transientRunning: return "bolt.circle"
        case .customEdge: return "pin"
        }
    }

    public static func defaultZones(for sourceMode: AppListSourceMode) -> [DockAppZone] {
        switch sourceMode {
        case .pinnedOnly:
            return [.pinnedStopped, .pinnedRunning]
        case .pinnedAndRunning:
            return [.pinnedStopped, .pinnedRunning, .transientRunning]
        case .runningOnly:
            return [.pinnedRunning, .transientRunning]
        }
    }

    public static func legacySourceMode(for zones: [DockAppZone]) -> AppListSourceMode {
        let set = Set(zones)
        let hasStopped = set.contains(.pinnedStopped)
        let hasTransient = set.contains(.transientRunning)
        if hasStopped && hasTransient {
            return .pinnedAndRunning
        } else if hasStopped {
            return .pinnedOnly
        } else if set.contains(.pinnedRunning) && !hasTransient {
            return .pinnedOnly
        } else {
            return .runningOnly
        }
    }
}

/// A rendered group of apps for a single `DockAppZone` inside an island.
public struct IslandZoneGroup: Identifiable, Equatable, Sendable {
    public let zone: DockAppZone
    public let apps: [StageAppItem]

    public var id: DockAppZone { zone }

    public init(zone: DockAppZone, apps: [StageAppItem]) {
        self.zone = zone
        self.apps = apps
    }
}

public enum RadialAppContentMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case pinnedAll = "pinned_all"
    case pinnedRunning = "pinned_running"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .pinnedAll: return L10n.t("全部圆环应用", "All Loop Apps")
        case .pinnedRunning: return L10n.t("仅已启动", "Running Only")
        }
    }

    public var detail: String {
        switch self {
        case .pinnedAll:
            return L10n.t("显示快捷圆环中的所有应用。", "Show all apps in Loop.")
        case .pinnedRunning:
            return L10n.t("仅显示运行中的应用。若都未启动，则显示全部。", "Show running apps in Loop, or all apps if none are running.")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "pinned_running":
            self = .pinnedRunning
        default:
            self = .pinnedAll
        }
    }
}

public enum AppManagerTab: String, CaseIterable, Identifiable, Sendable {
    case island
    case ring

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .island: return L10n.t("固定应用", "Pinned Apps")
        case .ring: return L10n.t("快捷圆环", "Loop")
        }
    }
}

public enum AppleGlassStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case clear = "clear"
    case regular = "regular"
    case frosted = "frosted"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .clear: return L10n.t("清透", "Clear")
        case .regular: return L10n.t("标准", "Regular")
        case .frosted: return L10n.t("柔和磨砂", "Frosted")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "regular": self = .regular
        case "frosted": self = .frosted
        default: self = .clear
        }
    }
}

public enum RadialTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case middleClickDrag = "middle_click_drag"
    case optionMiddleClick = "option_middle_click"
    case optionRightDrag = "option_right_drag"
    case customMouse = "custom_mouse"
    case disabled = "disabled"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .middleClickDrag: return L10n.t("中键拖动", "Middle-Click")
        case .optionMiddleClick: return L10n.t("⌥ + 中键", "⌥ + Middle")
        case .optionRightDrag: return L10n.t("⌥ + 右键", "⌥ + Right")
        case .customMouse: return L10n.t("自定义按键", "Custom Button")
        case .disabled: return L10n.t("关闭", "Off")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "option_middle_click": self = .optionMiddleClick
        case "option_right_drag": self = .optionRightDrag
        case "custom_mouse": self = .customMouse
        case "disabled": self = .disabled
        default: self = .middleClickDrag
        }
    }
}

public enum RadialKeyboardTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled = "disabled"
    case keyCombo = "key_combo"
    case modifierHold = "modifier_hold"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disabled: return L10n.t("关闭", "Off")
        case .keyCombo: return L10n.t("快捷键", "Key Shortcut")
        case .modifierHold: return L10n.t("长按修饰键（触控板推荐）", "Hold Modifier Key (Trackpad)")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "key_combo": self = .keyCombo
        case "modifier_hold": self = .modifierHold
        case "disabled": self = .disabled
        default: self = .disabled
        }
    }
}

public enum RadialModifierKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftOption = "left_option"
    case leftControl = "left_control"
    case fnKey = "fn_key"
    case rightOption = "right_option"
    case rightCommand = "right_command"
    case controlOption = "control_option"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .leftOption: return L10n.t("左 ⌥", "Left ⌥")
        case .leftControl: return L10n.t("左 ⌃", "Left ⌃")
        case .fnKey: return "Fn"
        case .rightOption: return L10n.t("右 ⌥", "Right ⌥")
        case .rightCommand: return L10n.t("右 ⌘", "Right ⌘")
        case .controlOption: return "⌃ + ⌥"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RadialModifierKey(rawValue: raw) ?? .leftOption
    }
}

public struct CustomKeyCombo: Codable, Equatable, Hashable, Sendable {
    public static let modControl: UInt32 = 1 << 0
    public static let modOption: UInt32 = 1 << 1
    public static let modShift: UInt32 = 1 << 2
    public static let modCommand: UInt32 = 1 << 3

    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let optionTab = CustomKeyCombo(keyCode: 48, modifiers: modOption)
    public static let numberKeyCodes: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    public static let optionSpace = CustomKeyCombo(keyCode: 49, modifiers: modOption)
    public static let optionA = CustomKeyCombo(keyCode: 0, modifiers: modOption)
    public static let controlOptionSpace = CustomKeyCombo(keyCode: 49, modifiers: modControl | modOption)
    public static let controlOptionRight = CustomKeyCombo(keyCode: 124, modifiers: modControl | modOption)
    public static let optionQ = CustomKeyCombo(keyCode: 12, modifiers: modOption)
    public static let optionS = CustomKeyCombo(keyCode: 1, modifiers: modOption)

    public var isValidShortcut: Bool {
        modifiers != 0 || Self.isFunctionKey(keyCode)
    }

    public var displayString: String {
        Self.modifiersDisplayString(modifiers) + Self.keyDisplayName(for: keyCode)
    }

    public static func modifiersDisplayString(_ modifiers: UInt32) -> String {
        var s = ""
        if (modifiers & modControl) != 0 { s += "⌃" }
        if (modifiers & modOption) != 0 { s += "⌥" }
        if (modifiers & modShift) != 0 { s += "⇧" }
        if (modifiers & modCommand) != 0 { s += "⌘" }
        return s
    }

    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80].contains(keyCode)
    }

    public static func keyDisplayName(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "Return"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "Tab"
        case 49: return " Space"
        case 50: return "`"
        case 51: return "Delete"
        case 53: return "Esc"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 118: return "F4"
        case 120: return "F2"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "Key(\(keyCode))"
        }
    }
}

/// Where the Loop-style radial switcher or Split Ring places the window (previewed live before release).
public enum RadialLayoutTarget: String, Codable, CaseIterable, Identifiable, Sendable {
    case stage = "stage"
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case topHalf = "top_half"
    case bottomHalf = "bottom_half"
    case topLeftQuarter = "top_left_quarter"
    case topRightQuarter = "top_right_quarter"
    case bottomLeftQuarter = "bottom_left_quarter"
    case bottomRightQuarter = "bottom_right_quarter"
    case maximize = "maximize"
    case center = "center"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .stage: return L10n.t("保持原位", "Keep Window")
        case .leftHalf: return L10n.t("左半屏 1/2", "Left Half 1/2")
        case .rightHalf: return L10n.t("右半屏 1/2", "Right Half 1/2")
        case .topHalf: return L10n.t("上半屏", "Top Half")
        case .bottomHalf: return L10n.t("下半屏", "Bottom Half")
        case .topLeftQuarter: return L10n.t("左上角 1/4", "Top-Left 1/4")
        case .topRightQuarter: return L10n.t("右上角 1/4", "Top-Right 1/4")
        case .bottomLeftQuarter: return L10n.t("左下角 1/4", "Bottom-Left 1/4")
        case .bottomRightQuarter: return L10n.t("右下角 1/4", "Bottom-Right 1/4")
        case .maximize: return L10n.t("全屏最大化", "Maximize")
        case .center: return L10n.t("居中", "Center")
        }
    }

    public var shortLabel: String {
        switch self {
        case .stage: return L10n.t("原位", "Keep")
        case .leftHalf: return L10n.t("左 1/2", "L 1/2")
        case .rightHalf: return L10n.t("右 1/2", "R 1/2")
        case .topHalf: return L10n.t("上 1/2", "T 1/2")
        case .bottomHalf: return L10n.t("下 1/2", "B 1/2")
        case .topLeftQuarter: return "↖ 1/4"
        case .topRightQuarter: return "↗ 1/4"
        case .bottomLeftQuarter: return "↙ 1/4"
        case .bottomRightQuarter: return "↘ 1/4"
        case .maximize: return L10n.t("最大", "Max")
        case .center: return L10n.t("居中", "Center")
        }
    }

    public var isSplitLayout: Bool {
        switch self {
        case .stage, .maximize, .center:
            return false
        default:
            return true
        }
    }

    public var symbolName: String {
        switch self {
        case .stage: return "rectangle.inset.filled"
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeftQuarter: return "rectangle.inset.topleft.filled"
        case .topRightQuarter: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter: return "rectangle.inset.bottomright.filled"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .center: return "rectangle.center.inset.filled"
        }
    }

    public func advanced(by step: Int) -> RadialLayoutTarget {
        let all = RadialLayoutTarget.allCases
        guard let idx = all.firstIndex(of: self) else { return self }
        let next = ((idx + step) % all.count + all.count) % all.count
        return all[next]
    }

    /// Loop-style scroll cycling between vertical halves and fullscreen / center variants.
    public func cycledVariant(step: Int) -> RadialLayoutTarget {
        let cycleGroup: [RadialLayoutTarget]
        switch self {
        case .topHalf, .maximize:
            cycleGroup = [.topHalf, .maximize]
        case .bottomHalf, .center:
            cycleGroup = [.bottomHalf, .center]
        default:
            return self
        }
        guard let idx = cycleGroup.firstIndex(of: self) else { return self }
        let next = ((idx + step) % cycleGroup.count + cycleGroup.count) % cycleGroup.count
        return cycleGroup[next]
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RadialLayoutTarget(rawValue: raw) ?? .stage
    }
}

public enum DockEdgePosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case top = "top"
    case bottom = "bottom"
    case left = "left"
    case right = "right"

    public var id: String { rawValue }

    public var isVertical: Bool {
        self == .left || self == .right
    }

    public var label: String {
        switch self {
        case .top: return L10n.t("顶部", "Top")
        case .bottom: return L10n.t("底部", "Bottom")
        case .left: return L10n.t("左侧", "Left")
        case .right: return L10n.t("右侧", "Right")
        }
    }
}

/// Where the edge Dock was dropped, as a share of the screen's usable area, so it holds on any display.
/// Without one the Dock sits in the middle of its edge.
public struct IslandPlacement: Codable, Equatable, Sendable {
    /// Along a horizontal edge only `x` counts, along a vertical one only `y`. Afloat, both do:
    /// they mark the middle of the side the Dock opens from.
    public var x: Double
    public var y: Double
    /// Away from every edge.
    public var floats: Bool

    public init(x: Double, y: Double, floats: Bool) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
        self.floats = floats
    }

    /// A quiet spot low on the screen, for choosing "Anywhere" without dragging.
    public static let defaultFloating = IslandPlacement(x: 0.5, y: 0.88, floats: true)
}

public enum IslandExpandAxis: String, Codable, CaseIterable, Identifiable, Sendable {
    case alongEdge = "along_edge"
    case perpendicular = "perpendicular"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .alongEdge: return L10n.t("沿边缘展开", "Along Screen Edge")
        case .perpendicular: return L10n.t("垂直弹出", "Perpendicular Drawer")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = (raw == "perpendicular") ? .perpendicular : .alongEdge
    }
}

public enum StageLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case monocleStack = "monocle_stack"
    case split2 = "split_2"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .monocleStack: return L10n.t("同框叠放（零晃动）", "Stacked Stage (Zero Shake)")
        case .split2: return L10n.t("分屏", "Side-by-Side Split")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "split_2":
            self = .split2
        default:
            self = .monocleStack
        }
    }
}

public enum ToggleHotkeyPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled = "disabled"
    case optionSpace = "option_space"
    case optionA = "option_a"
    case controlOptionSpace = "control_option_space"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disabled: return L10n.t("无", "None")
        case .optionSpace: return "⌥ Space"
        case .optionA: return "⌥ A"
        case .controlOptionSpace: return "⌃⌥ Space"
        }
    }

    public var keyCombo: CustomKeyCombo? {
        switch self {
        case .disabled: return nil
        case .optionSpace: return .optionSpace
        case .optionA: return .optionA
        case .controlOptionSpace: return .controlOptionSpace
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ToggleHotkeyPreset(rawValue: raw) ?? .disabled
    }
}

public enum NumberSwitchModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case command = "command"
    case option = "option"
    case control = "control"
    case controlOption = "control_option"
    case optionShift = "option_shift"
    case controlShift = "control_shift"
    case commandShift = "command_shift"
    case custom = "custom"
    case disabled = "disabled"

    public static let selectableCases: [NumberSwitchModifier] = [
        .disabled, .option, .control, .custom
    ]

    public var id: String { rawValue }

    public var portableModifiers: UInt32? {
        switch self {
        case .command: return CustomKeyCombo.modCommand
        case .option: return CustomKeyCombo.modOption
        case .control: return CustomKeyCombo.modControl
        case .controlOption: return CustomKeyCombo.modControl | CustomKeyCombo.modOption
        case .optionShift: return CustomKeyCombo.modOption | CustomKeyCombo.modShift
        case .controlShift: return CustomKeyCombo.modControl | CustomKeyCombo.modShift
        case .commandShift: return CustomKeyCombo.modCommand | CustomKeyCombo.modShift
        case .custom, .disabled: return nil
        }
    }

    public var label: String {
        switch self {
        case .command: return L10n.t("⌘ + 1~9", "⌘ + 1–9")
        case .option: return L10n.t("⌥ + 1~9", "⌥ + 1–9")
        case .control: return L10n.t("⌃ + 1~9", "⌃ + 1–9")
        case .controlOption: return L10n.t("⌃⌥ + 1~9", "⌃⌥ + 1–9")
        case .optionShift: return L10n.t("⌥⇧ + 1~9", "⌥⇧ + 1–9")
        case .controlShift: return L10n.t("⌃⇧ + 1~9", "⌃⇧ + 1–9")
        case .commandShift: return L10n.t("⇧⌘ + 1~9", "⇧⌘ + 1–9")
        case .custom: return L10n.t("自定义修饰键", "Custom Modifiers")
        case .disabled: return L10n.t("关闭", "Off")
        }
    }

    public var symbolPrefix: String? {
        guard let mods = portableModifiers else { return nil }
        return CustomKeyCombo.modifiersDisplayString(mods)
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = NumberSwitchModifier(rawValue: raw) ?? .command
    }
}

public enum IndicatorStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case dot = "dot"
    case pill = "pill"
    case hidden = "hidden"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dot: return L10n.t("圆点", "Dot")
        case .pill: return L10n.t("光条", "Pill")
        case .hidden: return L10n.t("关闭", "Off")
        }
    }
}

public enum IndicatorColorPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case classic = "classic"
    case emerald = "emerald"
    case accent = "accent"
    case skyBlue = "sky_blue"
    case amber = "amber"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .classic: return L10n.t("自动（自适应明暗）", "Auto (Adaptive)")
        case .emerald: return L10n.t("翡翠绿", "Emerald")
        case .accent: return L10n.t("跟随系统强调色", "System Accent")
        case .skyBlue: return L10n.t("天青蓝", "Sky Blue")
        case .amber: return L10n.t("琥珀暖橙", "Amber")
        }
    }
}

public enum LoopRadialStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case classicTahoe = "classic_tahoe"
    case solidDial = "solid_dial"
    case minimalHalo = "minimal_halo"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .classicTahoe: return L10n.t("经典圆环", "Classic Ring")
        case .solidDial: return L10n.t("饱满表盘", "Solid Dial")
        case .minimalHalo: return L10n.t("极简光环", "Minimal Halo")
        }
    }

    public var symbolName: String {
        switch self {
        case .classicTahoe: return "circle.circle"
        case .solidDial: return "circle.fill"
        case .minimalHalo: return "circle"
        }
    }

    public var defaultThickness: Double {
        switch self {
        case .classicTahoe: return 32
        case .solidDial: return 48
        case .minimalHalo: return 12
        }
    }

    public var defaultCornerRatio: Double {
        return 1.0
    }

    public var usesRingGeometry: Bool {
        self != .solidDial
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "solid_dial": self = .solidDial
        case "minimal_halo", "icon_orbit": self = .minimalHalo
        default: self = .classicTahoe
        }
    }
}

public enum LoopAccentTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case ocean = "ocean"
    case adaptiveApp = "adaptive_app"
    case system = "system"
    case appleGlass = "apple_glass"
    case emerald = "emerald"
    case sunset = "sunset"
    case nebula = "nebula"
    case monochrome = "monochrome"
    case custom = "custom"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ocean: return L10n.t("海洋蓝", "Ocean Blue")
        case .adaptiveApp: return L10n.t("跟随应用色", "Follow App")
        case .system: return L10n.t("跟随系统", "System Accent")
        case .appleGlass: return L10n.t("液态玻璃", "Liquid Glass")
        case .emerald: return L10n.t("翡翠青", "Emerald")
        case .sunset: return L10n.t("日落霓虹", "Sunset Neon")
        case .nebula: return L10n.t("星云紫", "Nebula Purple")
        case .monochrome: return L10n.t("极简黑白", "Monochrome")
        case .custom: return L10n.t("自定义", "Custom")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LoopAccentTheme(rawValue: raw) ?? .ocean
    }
}

/// Configurable mouse/trackpad gesture for entering the 8-direction Split Ring.
public enum SplitMouseTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case optionMiddle = "option_middle"
    case optionScroll = "option_scroll"
    case optionRight = "option_right"
    case customMouse = "custom_mouse"
    case disabled = "disabled"

    public static let selectableCases: [SplitMouseTriggerMode] = [
        .disabled, .optionMiddle, .optionRight, .customMouse
    ]

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .optionMiddle: return L10n.t("⌥ + 鼠标中键", "⌥ + Middle-Click")
        case .optionScroll: return L10n.t("⌥ + 滚轮（已停用）", "⌥ + Scroll (Retired)")
        case .optionRight: return L10n.t("⌥ + 鼠标右键", "⌥ + Right-Click")
        case .customMouse: return L10n.t("自定义鼠标按键", "Custom Mouse Button")
        case .disabled: return L10n.t("无", "None")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "option_scroll" {
            self = .disabled
        } else {
            self = SplitMouseTriggerMode(rawValue: raw) ?? .disabled
        }
    }
}

/// How many fingers a gesture on the open ring takes.
public enum RingGestureFingers: String, Codable, CaseIterable, Identifiable, Sendable {
    case two, three, off

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .two: return L10n.t("双指", "Two Fingers")
        case .three: return L10n.t("三指", "Three Fingers")
        case .off: return L10n.t("关闭", "Off")
        }
    }
}

/// What tapping Right-Click while holding Middle-Click (or a custom side button) triggers.
public enum MouseChordAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case cursorIsland = "cursor_island"
    case splitRing = "split_ring"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disabled: return L10n.t("关闭", "Off")
        case .cursorIsland: return L10n.t("光标 Dock", "Cursor Dock")
        case .splitRing: return L10n.t("分屏环", "Split Ring")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MouseChordAction(rawValue: raw) ?? .cursorIsland
    }
}

/// Remembers the active device tab in Controls settings (mouse and trackpad/keyboard triggers both remain active simultaneously).
public enum InputControlMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case trackpad = "trackpad"
    case mouse = "mouse"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .trackpad: return L10n.t("触控板", "Trackpad")
        case .mouse: return L10n.t("鼠标", "Mouse")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = (raw == "mouse") ? .mouse : .trackpad
    }
}

/// Role swap between long-pressing `⌥` vs `⌥ + Tab` on keyboard.
public enum OptionKeyboardRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case holdAppTabSplit = "hold_app_tab_split"
    case holdSplitTabApp = "hold_split_tab_app"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disabled: return L10n.t("关闭", "Off")
        case .holdAppTabSplit: return L10n.t("长按 ⌥ 切应用 / ⌥ Tab 分屏", "Hold ⌥ App / ⌥ Tab Split")
        case .holdSplitTabApp: return L10n.t("长按 ⌥ 分屏 / ⌥ Tab 切应用", "Hold ⌥ Split / ⌥ Tab App")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = OptionKeyboardRole(rawValue: raw) ?? .holdAppTabSplit
    }
}

/// Modifier key held while scrolling on an open radial ring to resize the target window frame.
public enum RingResizeModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case command = "command"
    case option = "option"
    case control = "control"
    case shift = "shift"
    case disabled = "disabled"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .command: return "⌘ Command"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shift: return "⇧ Shift"
        case .disabled: return L10n.t("关闭", "Off")
        }
    }

    public func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .command: return flags.contains(.command)
        case .option: return flags.contains(.option)
        case .control: return flags.contains(.control)
        case .shift: return flags.contains(.shift)
        case .disabled: return false
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RingResizeModifier(rawValue: raw) ?? .command
    }
}

public enum ModifierKeyConflict: Equatable, Sendable {
    case appAndSplitSameKey
    case appAndResizeSameKey
    case splitAndResizeSameKey
    case splitGestureAndResizeSameKey

    public var message: String {
        switch self {
        case .appAndSplitSameKey:
            return L10n.t("「切应用长按修饰键」与「分屏长按修饰键」冲突，请设为不同按键。", "Loop hold key conflicts with Split Ring hold key.")
        case .appAndResizeSameKey:
            return L10n.t("「切应用长按修饰键」与「缩放窗口修饰键」冲突，会导致呼出后直接进入缩放模式。", "Loop hold key conflicts with Window Resize key.")
        case .splitAndResizeSameKey:
            return L10n.t("「分屏长按修饰键」与「缩放窗口修饰键」冲突，会导致呼出后直接进入缩放模式。", "Split Ring hold key conflicts with Window Resize key.")
        case .splitGestureAndResizeSameKey:
            return L10n.t("「分屏手势（⌥）」与「缩放窗口修饰键（⌥）」冲突，请将缩放键改为 ⌘ 或 ⇧。", "Split gesture (⌥) conflicts with Window Resize key (⌥); switch Resize key to ⌘ or ⇧.")
        }
    }
}

public enum AnimationSpeedPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case instant = "instant"
    case fast = "fast"
    case smooth = "smooth"
    case relaxed = "relaxed"

    public static let speeds: [Self] = [.fast, .smooth, .relaxed]

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .instant: return L10n.t("即时", "Instant")
        case .fast: return L10n.t("快速", "Fast")
        case .smooth: return L10n.t("标准", "Standard")
        case .relaxed: return L10n.t("舒缓", "Relaxed")
        }
    }

    public var label: String {
        switch self {
        case .instant: return L10n.t("即时（无动画）", "Instant (No Animation)")
        case .fast: return L10n.t("快速", "Fast")
        case .smooth: return L10n.t("标准", "Standard")
        case .relaxed: return L10n.t("舒缓", "Relaxed")
        }
    }

    public var sliderIndex: Double {
        switch self {
        case .instant: return 0
        case .fast: return 1
        case .smooth: return 2
        case .relaxed: return 3
        }
    }

    public static func from(sliderIndex: Double) -> AnimationSpeedPreset {
        let clamped = min(3, max(0, Int(round(sliderIndex))))
        return allCases[clamped]
    }

    public var isInstant: Bool { self == .instant }

    public var springScale: Double {
        switch self {
        case .instant: return 0.0
        case .fast: return 0.78
        case .smooth: return 1.0
        case .relaxed: return 1.35
        }
    }

    public var dockFrameDuration: Double {
        switch self {
        case .instant: return 0.0
        case .fast: return 0.17
        case .smooth: return 0.24
        case .relaxed: return 0.34
        }
    }

    public var ringSpringResponse: Double {
        switch self {
        case .instant: return 0.0
        case .fast: return 0.20
        case .smooth: return 0.28
        case .relaxed: return 0.40
        }
    }

    public var previewFrameDuration: Double {
        switch self {
        case .instant: return 0.0
        case .fast: return 0.15
        case .smooth: return 0.22
        case .relaxed: return 0.32
        }
    }

    public var fadeOutDuration: Double {
        switch self {
        case .instant: return 0.0
        case .fast: return 0.10
        case .smooth: return 0.14
        case .relaxed: return 0.22
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .smooth
    }
}

/// What the scroll wheel / trackpad scroll does over the island.
public enum ScrollWheelBehavior: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Scroll browses the icon tray; hold ⌥ while scrolling to switch apps.
    case browse = "browse"
    /// Scroll switches apps; hold ⌥ while scrolling to browse the tray.
    case switchApps = "switch_apps"
    /// Scroll only ever browses the tray.
    case browseOnly = "browse_only"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .browse: return L10n.t("浏览图标（按住 ⌥ 切应用）", "Browse Icons (⌥ to Switch)")
        case .switchApps: return L10n.t("直接切应用（按住 ⌥ 浏览）", "Switch Apps (⌥ to Browse)")
        case .browseOnly: return L10n.t("仅浏览图标（不切应用）", "Browse Only")
        }
    }

    public var detail: String {
        switch self {
        case .browse: return L10n.t("滚动浏览应用，按住 ⌥ 滚动切换应用。", "Scroll to browse apps. Hold ⌥ and scroll to switch.")
        case .switchApps: return L10n.t("滚动直接切换应用，按住 ⌥ 再滚动浏览图标。", "Scroll to switch apps directly; hold ⌥ while scrolling to browse icons.")
        case .browseOnly: return L10n.t("滚动只浏览图标，永远不会切换应用。", "Scroll only browses icons and never switches apps.")
        }
    }

    /// Whether this scroll event should switch apps rather than browse.
    public func switchesApp(optionHeld: Bool) -> Bool {
        switch self {
        case .browse: return optionHeld
        case .switchApps: return !optionHeld
        case .browseOnly: return false
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ScrollWheelBehavior(rawValue: raw) ?? .browse
    }
}

/// How the Loop radial ring appears and dismisses.
public enum AppearAnimationStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 720° double-spin horizontal coin flip with mid-air toss arch and landing shimmer (default).
    case roll = "roll"
    /// 720° vertical mirror-plane double flip with top-down drop-in and polar glint splash.
    case mirrorFlip = "mirror_flip"
    /// Instant appear/dismiss with zero animation ("None").
    case flash = "flash"
    /// Sweeps open 0° -> 360° clockwise from 12 o'clock like an unfolding folding fan.
    case fanUnfold = "fan_unfold"
    /// Camera-iris blade rotation spiralling icons outward into orbit.
    case irisAperture = "iris_aperture"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .roll: return L10n.t("硬币翻转", "Coin Flip")
        case .mirrorFlip: return L10n.t("镜面翻转", "Mirror Flip")
        case .flash: return L10n.t("无", "None")
        case .fanUnfold: return L10n.t("折扇画圆", "Fan Unfold")
        case .irisAperture: return L10n.t("机械光圈", "Iris Aperture")
        }
    }

    public var symbolName: String {
        switch self {
        case .roll: return "rotate.3d"
        case .mirrorFlip: return "trapezoid.and.line.horizontal"
        case .flash: return "slash.circle"
        case .fanUnfold: return "fan.fill"
        case .irisAperture: return "camera.aperture"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "none" {
            self = .flash
            return
        }
        self = AppearAnimationStyle(rawValue: raw) ?? .roll
    }
}

/// How switching to an app behaves regarding window size & multi-monitor placement.
public enum MultiScreenAppPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case keepOriginalScreen = "keep_original_screen"
    case smartKeepOtherScreen = "smart_keep_other_screen"
    case followDockScreen = "follow_dock_screen"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keepOriginalScreen: return L10n.t("仅聚焦，保留原窗口位置与尺寸（推荐）", "Focus Only — Keep Size & Position (Recommended)")
        case .smartKeepOtherScreen: return L10n.t("当前屏自动铺满，副屏保留原位", "Fit Current Screen, Keep Other Displays")
        case .followDockScreen: return L10n.t("在边缘 Dock 所在屏幕铺满", "Fit Apps to the Edge Dock Display")
        }
    }

    public var detail: String {
        switch self {
        case .keepOriginalScreen:
            return L10n.t(
                "切换应用时保留窗口大小。分屏、指定布局或按住 ⌥ 点击时调整窗口。",
                "Switching apps focuses them without resizing or moving; windows are only resized on explicit split/tile actions or ⌥+Click."
            )
        case .smartKeepOtherScreen:
            return L10n.t(
                "当前屏幕上的应用切换时自动铺满可用区域，已在其他显示器上的应用保留其原位和分屏。",
                "Fit apps on the Edge Dock display and keep other windows in place."
            )
        case .followDockScreen:
            return L10n.t(
                "切换应用时，将窗口移到边缘 Dock 所在的屏幕并铺满。",
                "Fit apps to the display with Edge Dock."
            )
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MultiScreenAppPolicy(rawValue: raw) ?? .keepOriginalScreen
    }
}

/// Visual particle effect style rendered around the Loop radial switcher.
public enum LoopParticleStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case starlightConfetti = "starlight_confetti"
    case vortexMagic = "vortex_magic"
    case vortexFireworks = "vortex_fireworks"
    case vortexSpark = "vortex_spark"

    public var id: String { rawValue }

    public var isVortexStyle: Bool {
        switch self {
        case .vortexMagic, .vortexFireworks, .vortexSpark:
            return true
        default:
            return false
        }
    }

    public var label: String {
        switch self {
        case .off: return L10n.t("关闭", "Off")
        case .starlightConfetti: return L10n.t("璀璨星芒", "Starlight Confetti")
        case .vortexMagic: return L10n.t("魔法星环", "Magic Vortex")
        case .vortexFireworks: return L10n.t("璀璨烟花", "Fireworks")
        case .vortexSpark: return L10n.t("流星火花", "Meteor Spark")
        }
    }

    public var symbolName: String {
        switch self {
        case .off: return "circle.slash"
        case .starlightConfetti: return "star.fill"
        case .vortexMagic: return "wand.and.sparkles"
        case .vortexFireworks: return "fireworks"
        case .vortexSpark: return "flame.fill"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LoopParticleStyle(rawValue: raw) ?? .starlightConfetti
    }
}

public enum EdgeDockMode: CaseIterable, Sendable {
    case off, unlaunched, running, all
}

public enum DockAppList: String, Codable, Sendable {
    case shared
    case customEdge
}

public enum FloatingIslandLayoutStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case dualRow = "dual_row"
    case singleRow = "single_row"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dualRow: return L10n.t("双行分层", "2-Row Split")
        case .singleRow: return L10n.t("单行 Dock", "1-Row Dock")
        }
    }
}

/// What opens on the empty side after one side of the screen is split.
public enum SplitFillPicker: String, CaseIterable, Codable, Identifiable, Sendable {
    case off
    case cursorDock = "cursor_dock"
    case windows

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return L10n.t("关闭", "Off")
        case .cursorDock: return L10n.t("光标 Dock", "Cursor Dock")
        case .windows: return L10n.t("平铺窗口", "All Windows")
        }
    }
}

public struct StageSettings: Codable, Equatable, Sendable {
    public static let currentSettingsVersion: Int = 5

    public var settingsVersion: Int = StageSettings.currentSettingsVersion
    public var dockShape: DockShapeMode = .radialOnly
    public var dockPosition: DockEdgePosition = .bottom
    public var dockWidth: Double = 64
    public var customDockHeight: Double? = nil
    public var horizontalDockHeight: Double = 64
    public var customHorizontalDockWidth: Double? = nil
    public var circularDockDiameter: Double = 196
    public var iconSize: Double = 44
    public var magnificationScale: Double = 1.42
    public var iconSpacing: Double = 6
    public var dockGap: Double = 10
    public var outerMargin: Double = 8
    public var splitGap: Double = 8
    public var matchWindowHeight: Bool = false
    public var autoHideDock: Bool = false
    public var animateOpeningApps: Bool = true
    public var autoScaleIndicator: Bool = true
    public var dynamicIslandPinned: Bool = false
    public var dynamicIslandTheme: DynamicIslandTheme = .obsidian
    public var appearanceMode: AppAppearanceMode = .system
    /// The edge the Dock belongs to. Afloat, the side it opens away from: `.top` opens downward.
    public var islandPosition: DockEdgePosition = .top
    public var islandPlacement: IslandPlacement? = nil
    public var islandFloats: Bool { islandPlacement?.floats == true }
    /// Only a Dock attached to the top edge may cover the menu bar.
    public var islandCoversMenuBar: Bool { dockShape == .dynamicIsland && islandPosition == .top && !islandFloats }
    public var islandExpandAxis: IslandExpandAxis = .alongEdge
    public var islandCustomWidth: Double = 0
    public var islandCustomHeight: Double = 0
    public var islandContentPadding: Double = 18
    public var glassStyle: AppleGlassStyle = .clear
    public var glassOpacity: Double = 0.18
    public var glassSpecularIntensity: Double = 0.65
    /// Lets the ring body follow `glassOpacity` down to clear glass. Off keeps the near-opaque frosted body.
    public var ringFollowsGlassClarity: Bool = false
    public var hasCompletedOnboarding: Bool = false
    public var followActiveScreen: Bool = false
    public var radialTrigger: RadialTriggerMode = .middleClickDrag
    public var radialRingDiameter: Double = 300
    public var radialIconSize: Double = 46
    public var radialStyle: LoopRadialStyle = .classicTahoe
    public var radialTheme: LoopAccentTheme = .ocean
    public var customRingColorHex: String = "#0071EC"
    public var ringColorDepth: Double = 0.85
    public var radialThickness: Double = 32
    public var radialCornerRatio: Double = 1.0
    public var radialParticleEffects: Bool = true
    public var radialParticleStyle: LoopParticleStyle = .starlightConfetti
    public var previewBorderThickness: Double = 5.5
    public var previewCornerRadius: Double = 16

    public var smartZOrder: Bool = true
    public var launchAtLogin: Bool = false
    public var hideMenuBarIcon: Bool = false
    public var animationSpeed: AnimationSpeedPreset = .smooth
    private var lastAnimationSpeed: AnimationSpeedPreset = .smooth
    public var islandAnimationSpeed: AnimationSpeedPreset = .smooth
    public var ringAnimationSpeed: AnimationSpeedPreset = .smooth
    public var appearAnimationStyle: AppearAnimationStyle = .roll
    public var smoothWindowTransitions: Bool = true
    public var includePadding: Bool = true
    public var showRadialPreview: Bool = true
    public var radialHapticsEnabled: Bool = true
    public var useScreenWithCursor: Bool = true
    public var moveCursorWithWindow: Bool = false
    public var autoFitWindowOnSwitch: Bool = false
    public var pullCrossScreenAppsToIsland: Bool = false
    public var multiScreenAppPolicy: MultiScreenAppPolicy = .keepOriginalScreen

    /// A letter used only over a selected app or window. An empty string disables it.
    public var quickQuitKey: String = "Q"
    public var toggleHotkey: ToggleHotkeyPreset = .disabled
    public var customToggleShortcut: CustomKeyCombo? = nil
    public var cursorIslandEnabled: Bool = true
    public var cursorShortcutEnabled: Bool = true
    public var cursorIslandShortcut: CustomKeyCombo? = .optionSpace
    // Keep the original persisted key for existing configurations.
    public var cursorIslandSoundEffects: Bool = true
    public var isMuted: Bool {
        get { !cursorIslandSoundEffects }
        set { cursorIslandSoundEffects = !newValue }
    }
    public var moveScreenShortcutEnabled: Bool = true
    public var customMoveScreenShortcut: CustomKeyCombo? = nil
    public var radialKeyboardMode: RadialKeyboardTriggerMode = .modifierHold
    public var radialKeyboardShortcut: CustomKeyCombo = .optionQ
    public var splitRingHotkeyEnabled: Bool = false
    public var splitRingShortcut: CustomKeyCombo? = nil
    public var radialModifierKey: RadialModifierKey = .leftOption
    public var splitKeyboardMode: RadialKeyboardTriggerMode = .disabled
    public var splitModifierKey: RadialModifierKey = .leftControl
    public var splitModifierDoubleTap: Bool = false
    public var radialCustomMouseButton: Int = 3
    public var radialCustomMouseModifiers: UInt32 = 0
    public var splitMouseTrigger: SplitMouseTriggerMode = .disabled
    public var splitCustomMouseButton: Int = 2
    public var splitCustomMouseModifiers: UInt32 = CustomKeyCombo.modOption
    public var mouseChordAction: MouseChordAction = .cursorIsland
    public var cursorIslandMouseTrigger: SplitMouseTriggerMode = .disabled
    public var cursorIslandCustomMouseButton: Int = 3
    public var cursorIslandCustomMouseModifiers: UInt32 = 0
    public var inputControlMode: InputControlMode = .trackpad
    public var optionKeyboardRole: OptionKeyboardRole = .holdAppTabSplit
    public var ringResizeModifier: RingResizeModifier = .command
    public var ringScrollResizeEnabled: Bool = true
    /// Only `ringResizeSwipe` should read this: it leaves out whether resizing is on.
    public var ringResizeFingers: RingGestureFingers = .two
    public var ringSplitSwipe: RingGestureFingers = .two
    public var numberSwitchModifier: NumberSwitchModifier = .disabled
    public var customNumberSwitchModifiers: UInt32 = CustomKeyCombo.modCommand
    public var language: AppLanguage = .system
    /// Legacy flag, kept so older configs still decode. Superseded by `scrollWheelBehavior`.
    public var scrollWheelSwitchesApp: Bool = false
    public var scrollWheelBehavior: ScrollWheelBehavior = .browse

    public var radialAppOrderMode: RadialAppOrderMode = .addedOrder
    public var islandAppSource: AppListSourceMode = .pinnedAndRunning
    public var cursorIslandAppSource: AppListSourceMode = .pinnedAndRunning
    public var edgeAppList: DockAppList = .shared
    /// nil until the first switch to Custom. An empty custom list is intentional.
    public var customEdgeAppIDs: [String]?
    public var edgeIslandZones: [DockAppZone] = [.pinnedStopped, .pinnedRunning, .transientRunning]
    public var cursorIslandZones: [DockAppZone] = [.pinnedRunning, .transientRunning, .pinnedStopped]
    public var floatingIslandLayoutStyle: FloatingIslandLayoutStyle = .dualRow
    public var radialAppContent: RadialAppContentMode = .pinnedAll

    public var edgeDockMode: EdgeDockMode {
        guard dockShape == .dynamicIsland else { return .off }
        let zones = Self.sanitizedZones(edgeIslandZones)
        if zones.isEmpty { return .off }
        if zones == [.pinnedStopped] { return .unlaunched }
        return zones.contains(.pinnedStopped) ? .all : .running
    }

    public mutating func setEdgeFilter(_ mode: EdgeDockMode) {
        switch mode {
        case .off: return
        case .unlaunched: edgeIslandZones = [.pinnedStopped]
        case .running: edgeIslandZones = [.pinnedRunning]
        case .all: edgeIslandZones = [.pinnedStopped, .pinnedRunning]
        }
        if edgeAppList == .shared && mode != .unlaunched {
            edgeIslandZones.append(.transientRunning)
        }
        syncLegacyIslandSourcesFromZones()
    }

    public var isSplitIslandsPreset: Bool {
        dockShape == .dynamicIsland
            && edgeAppList == .shared
            && cursorIslandEnabled
            && Self.sanitizedZones(edgeIslandZones) == [.pinnedStopped]
            && Self.sanitizedZones(cursorIslandZones) == [.pinnedRunning, .transientRunning]
    }

    public var isFullDockPreset: Bool {
        dockShape == .dynamicIsland
            && edgeAppList == .shared
            && cursorIslandEnabled
            && Self.sanitizedZones(edgeIslandZones) == [.pinnedStopped, .pinnedRunning, .transientRunning]
            && Self.sanitizedZones(cursorIslandZones) == [.pinnedRunning, .transientRunning]
    }

    public var isCursorOnlyPreset: Bool {
        dockShape == .radialOnly
            && cursorIslandEnabled
            && Self.sanitizedZones(cursorIslandZones) == [.pinnedStopped, .pinnedRunning, .transientRunning]
    }

    public mutating func applySplitIslandsPreset() {
        edgeAppList = .shared
        dockShape = .dynamicIsland
        cursorIslandEnabled = true
        edgeIslandZones = [.pinnedStopped]
        cursorIslandZones = [.pinnedRunning, .transientRunning]
        syncLegacyIslandSourcesFromZones()
    }

    public mutating func applyFullDockPreset() {
        edgeAppList = .shared
        dockShape = .dynamicIsland
        cursorIslandEnabled = true
        edgeIslandZones = [.pinnedStopped, .pinnedRunning, .transientRunning]
        cursorIslandZones = [.pinnedRunning, .transientRunning]
        syncLegacyIslandSourcesFromZones()
    }

    public mutating func applyCursorOnlyPreset() {
        edgeAppList = .shared
        dockShape = .radialOnly
        cursorIslandEnabled = true
        edgeIslandZones = []
        cursorIslandZones = [.pinnedStopped, .pinnedRunning, .transientRunning]
        syncLegacyIslandSourcesFromZones()
    }

    public mutating func applyInputControlMode(_ mode: InputControlMode) {
        inputControlMode = mode
    }

    public enum IslandZoneTrayTarget: String, Sendable {
        case dock
        case edge
        case cursor
    }

    public mutating func syncLegacyIslandSourcesFromZones() {
        edgeIslandZones = Self.sanitizedZones(edgeIslandZones)
        cursorIslandZones = Self.sanitizedZones(cursorIslandZones)
        islandAppSource = DockAppZone.legacySourceMode(for: edgeIslandZones)
        cursorIslandAppSource = DockAppZone.legacySourceMode(for: cursorIslandZones)
    }

    /// Reorders or moves a `DockAppZone` pill across the Dock palette, Edge Island, and Cursor Island trays.
    public mutating func moveDockZone(
        _ zone: DockAppZone,
        from source: IslandZoneTrayTarget,
        to destination: IslandZoneTrayTarget,
        onto targetZone: DockAppZone? = nil
    ) {
        if destination == .dock {
            if source == .edge {
                edgeIslandZones.removeAll { $0 == zone }
            } else if source == .cursor {
                cursorIslandZones.removeAll { $0 == zone }
            }
            syncLegacyIslandSourcesFromZones()
            return
        }

        if source == .edge && destination == .cursor {
            edgeIslandZones.removeAll { $0 == zone }
        } else if source == .cursor && destination == .edge {
            cursorIslandZones.removeAll { $0 == zone }
        }

        var list = (destination == .edge) ? edgeIslandZones : cursorIslandZones
        let originalList = list
        let oldIndex = list.firstIndex(of: zone)
        list.removeAll { $0 == zone }

        if let targetZone, targetZone != zone, let origTargetIdx = originalList.firstIndex(of: targetZone) {
            let newTargetIdx = list.firstIndex(of: targetZone) ?? list.count
            if let oldIndex, source == destination, oldIndex < origTargetIdx {
                list.insert(zone, at: min(list.count, newTargetIdx + 1))
            } else {
                list.insert(zone, at: min(list.count, newTargetIdx))
            }
        } else if oldIndex != nil && source == destination && targetZone == zone {
            // Dropped back onto itself: keep position unchanged.
            list = originalList
        } else {
            list.append(zone)
        }

        if destination == .edge {
            edgeIslandZones = Self.sanitizedZones(list)
            if dockShape == .radialOnly {
                dockShape = .dynamicIsland
            }
        } else {
            cursorIslandZones = Self.sanitizedZones(list)
        }
        syncLegacyIslandSourcesFromZones()
    }

    public mutating func removeDockZone(_ zone: DockAppZone, from tray: IslandZoneTrayTarget) {
        moveDockZone(zone, from: tray, to: .dock)
    }
    public var radialMaxAppCount: Int = 10
    public var ignoredRunningBundleIDs: [String] = []
    public var excludedAppBundleIDs: [String] = []
    public var autoCheckForUpdates: Bool = true
    public var indicatorStyle: IndicatorStyle = .dot
    public var indicatorColor: IndicatorColorPreset = .classic
    public var indicatorSize: Double = 4.5
    public var showInactiveIndicator: Bool = false
    public var showNotificationBadges: Bool = true
    public var windowDragSnapEnabled: Bool = true
    public var windowDragSnapTopBarEnabled: Bool = true
    public var splitAutoFillEnabled: Bool = true
    /// After one side is split and the other is empty, open the Cursor Dock there to pick an app.
    public var splitFillPicker: SplitFillPicker = .off
    public var opensSplitFillPicker: Bool {
        splitFillPicker == .windows || (splitFillPicker == .cursorDock && cursorIslandEnabled)
    }

    private enum RetiredKeys: String, CodingKey { case splitOpensCursorDock }
    public var syncWithSystemDock: Bool = false

    public mutating func applySystemDockAppearance(
        iconSize targetIconSize: Double,
        magnificationScale targetMag: Double,
        position targetPosition: DockEdgePosition,
        pinnedExpanded targetPinned: Bool
    ) {
        iconSize = min(64.0, max(28.0, round(targetIconSize)))
        magnificationScale = targetMag <= 1.02 ? 1.0 : min(1.80, max(1.04, (targetMag * 50.0).rounded() / 50.0))
        islandPosition = targetPosition
        islandPlacement = nil
        dynamicIslandPinned = targetPinned
        islandCustomWidth = 0
        islandCustomHeight = 0
    }

    public var effectiveDockThickness: Double {
        min(104, max(46, round(iconSize + max(18, iconSize * 0.42))))
    }

    public var effectiveOuterMargin: Double {
        includePadding ? max(0, outerMargin) : 0
    }

    public var effectiveParticleStyle: LoopParticleStyle {
        radialParticleStyle
    }

    public var effectiveToggleShortcut: CustomKeyCombo? {
        customToggleShortcut ?? toggleHotkey.keyCombo
    }

    public var effectiveCursorIslandShortcut: CustomKeyCombo? {
        cursorIslandEnabled && cursorShortcutEnabled ? (cursorIslandShortcut ?? .optionSpace) : nil
    }

    public var effectiveMoveScreenShortcut: CustomKeyCombo? {
        moveScreenShortcutEnabled ? (customMoveScreenShortcut ?? .controlOptionRight) : nil
    }

    public var activeRadialKeyboardShortcut: CustomKeyCombo? {
        radialKeyboardMode == .keyCombo ? radialKeyboardShortcut : nil
    }

    public var effectiveSplitRingShortcut: CustomKeyCombo {
        splitRingShortcut ?? .optionS
    }

    public var activeSplitRingShortcut: CustomKeyCombo? {
        splitKeyboardMode == .keyCombo ? effectiveSplitRingShortcut : nil
    }

    public static func modifierKeysConflict(_ a: RadialModifierKey, _ b: RadialModifierKey) -> Bool {
        if a == b { return true }
        switch (a, b) {
        case (.controlOption, .leftOption), (.controlOption, .rightOption), (.controlOption, .leftControl),
             (.leftOption, .controlOption), (.rightOption, .controlOption), (.leftControl, .controlOption):
            return true
        default:
            return false
        }
    }

    public static func modifierKey(_ key: RadialModifierKey, conflictsWith resize: RingResizeModifier) -> Bool {
        switch resize {
        case .option:
            return key == .leftOption || key == .rightOption || key == .controlOption
        case .control:
            return key == .leftControl || key == .controlOption
        case .command:
            return key == .rightCommand
        case .shift, .disabled:
            return false
        }
    }

    public var splitGestureUsesOption: Bool {
        switch splitMouseTrigger {
        case .optionMiddle, .optionScroll, .optionRight:
            return true
        case .customMouse:
            return (splitCustomMouseModifiers & CustomKeyCombo.modOption) != 0
        case .disabled:
            return false
        }
    }

    public func modifierKeyConflicts() -> [ModifierKeyConflict] {
        var conflicts: [ModifierKeyConflict] = []
        let appHoldActive = (radialKeyboardMode == .modifierHold)
        let splitHoldActive = (splitKeyboardMode == .modifierHold)
        if appHoldActive && splitHoldActive && Self.modifierKeysConflict(radialModifierKey, splitModifierKey) {
            conflicts.append(.appAndSplitSameKey)
        }
        return conflicts
    }

    public mutating func resolveModifierKeyConflicts() {
        if radialKeyboardMode == .modifierHold && splitKeyboardMode == .modifierHold
            && Self.modifierKeysConflict(radialModifierKey, splitModifierKey) {
            let candidates: [RadialModifierKey] = [.leftControl, .leftOption, .rightOption, .fnKey, .rightCommand]
            if let safe = candidates.first(where: { !Self.modifierKeysConflict($0, radialModifierKey) }) {
                splitModifierKey = safe
            }
        }
    }

    public var customMouseTriggerDisplayString: String {
        let modPrefix = CustomKeyCombo.modifiersDisplayString(radialCustomMouseModifiers)
        let btnName: String
        switch radialCustomMouseButton {
        case 1: btnName = L10n.t("鼠标右键", "Right-Click")
        case 2: btnName = L10n.t("鼠标中键", "Middle-Click")
        default: btnName = L10n.t("鼠标侧键 \(radialCustomMouseButton + 1)", "Mouse Button \(radialCustomMouseButton + 1)")
        }
        return modPrefix.isEmpty ? btnName : "\(modPrefix) + \(btnName)"
    }

    public var splitCustomMouseDisplayString: String {
        let modPrefix = CustomKeyCombo.modifiersDisplayString(splitCustomMouseModifiers)
        let btnName: String
        switch splitCustomMouseButton {
        case 1: btnName = L10n.t("鼠标右键", "Right-Click")
        case 2: btnName = L10n.t("鼠标中键", "Middle-Click")
        default: btnName = L10n.t("鼠标侧键 \(splitCustomMouseButton + 1)", "Mouse Button \(splitCustomMouseButton + 1)")
        }
        return modPrefix.isEmpty ? btnName : "\(modPrefix) + \(btnName)"
    }

    public var cursorIslandCustomMouseDisplayString: String {
        let modPrefix = CustomKeyCombo.modifiersDisplayString(cursorIslandCustomMouseModifiers)
        let btnName: String
        switch cursorIslandCustomMouseButton {
        case 1: btnName = L10n.t("鼠标右键", "Right-Click")
        case 2: btnName = L10n.t("鼠标中键", "Middle-Click")
        default: btnName = L10n.t("鼠标侧键 \(cursorIslandCustomMouseButton + 1)", "Mouse Button \(cursorIslandCustomMouseButton + 1)")
        }
        return modPrefix.isEmpty ? btnName : "\(modPrefix) + \(btnName)"
    }

    public mutating func applyOptionKeyboardRole(_ role: OptionKeyboardRole) {
        optionKeyboardRole = role
        switch role {
        case .disabled: break
        case .holdSplitTabApp:
            let chosenMod: RadialModifierKey = (radialKeyboardMode == .modifierHold
                && (radialModifierKey == .leftOption || radialModifierKey == .rightOption))
                ? radialModifierKey
                : .leftOption
            splitKeyboardMode = .modifierHold
            splitModifierKey = chosenMod
            radialKeyboardMode = .disabled
            splitRingHotkeyEnabled = false
        case .holdAppTabSplit:
            let chosenMod: RadialModifierKey = (splitKeyboardMode == .modifierHold
                && (splitModifierKey == .leftOption || splitModifierKey == .rightOption))
                ? splitModifierKey
                : .leftOption
            radialKeyboardMode = .modifierHold
            radialModifierKey = chosenMod
            splitKeyboardMode = .disabled
            splitRingHotkeyEnabled = false
        }
    }

    public var effectiveNumberSwitchModifiers: UInt32? {
        switch numberSwitchModifier {
        case .disabled:
            return nil
        case .custom:
            return customNumberSwitchModifiers != 0 ? customNumberSwitchModifiers : CustomKeyCombo.modCommand
        default:
            return numberSwitchModifier.portableModifiers
        }
    }

    public var effectiveNumberSwitchSymbolPrefix: String? {
        guard let mods = effectiveNumberSwitchModifiers else { return nil }
        return CustomKeyCombo.modifiersDisplayString(mods)
    }

    private static func sortedFrequentFirst(
        _ indexedPool: [(offset: Int, element: StageAppItem)],
        runningBundleIDs: Set<String>,
        usageCounts: [String: Int],
        lastUsedTimestamps: [String: Double]
    ) -> [StageAppItem] {
        indexedPool.sorted { lhs, rhs in
            let lid = lhs.element.bundleIdentifier
            let rid = rhs.element.bundleIdentifier
            let lCount = usageCounts[lid] ?? 0
            let rCount = usageCounts[rid] ?? 0
            if lCount != rCount { return lCount > rCount }

            let lTime = lastUsedTimestamps[lid] ?? 0
            let rTime = lastUsedTimestamps[rid] ?? 0
            if lTime != rTime { return lTime > rTime }

            let lRun = runningBundleIDs.contains(lid)
            let rRun = runningBundleIDs.contains(rid)
            if lRun != rRun { return lRun }

            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    public static func movedArray<T>(_ array: [T], fromOffsets source: IndexSet, toOffset destination: Int) -> [T] {
        let validSource = IndexSet(source.filter { $0 >= 0 && $0 < array.count })
        guard !validSource.isEmpty else { return array }
        let clampedDest = min(array.count, max(0, destination))
        let moving = validSource.map { array[$0] }
        let precedingCount = validSource.count(where: { $0 < clampedDest })
        var remaining: [T] = []
        remaining.reserveCapacity(array.count - moving.count)
        for (idx, item) in array.enumerated() where !validSource.contains(idx) {
            remaining.append(item)
        }
        let insertAt = min(remaining.count, max(0, clampedDest - precedingCount))
        remaining.insert(contentsOf: moving, at: insertAt)
        return remaining
    }

    /// Resolves Ring-pinned apps ordered by the independent `ringAppOrder` list,
    /// appending any newly pinned Ring apps not yet recorded in `ringAppOrder`.
    public static func resolvedRingPinnedApps(
        pinnedApps: [StageAppItem],
        ringAppOrder: [String]
    ) -> [StageAppItem] {
        let ringPinned = pinnedApps.filter(\.pinInRing)
        var byID: [String: StageAppItem] = [:]
        for item in ringPinned {
            byID[item.bundleIdentifier] = item
        }
        var result: [StageAppItem] = []
        var seen: Set<String> = []
        for bid in ringAppOrder {
            if let item = byID[bid], !seen.contains(bid) {
                result.append(item)
                seen.insert(bid)
            }
        }
        for item in ringPinned where !seen.contains(item.bundleIdentifier) {
            result.append(item)
            seen.insert(item.bundleIdentifier)
        }
        return result
    }

    /// Formats the 12-o'clock-based clockwise direction label (e.g. "12:00", "1:30", "3:00")
    /// matching DisplayGeometry's radial sector layout.
    public static func clockPositionLabel(index: Int, total: Int) -> String {
        let safeTotal = max(1, total)
        let normIndex = ((index % safeTotal) + safeTotal) % safeTotal
        let rawMinutes = (Double(normIndex) / Double(safeTotal)) * 720.0
        let snapped = (Int((rawMinutes / 15.0).rounded()) * 15) % 720
        let hour = snapped / 60 == 0 ? 12 : snapped / 60
        let minute = snapped % 60
        return String(format: "%d:%02d", hour, minute)
    }

    /// Composes the Dynamic Island sections from pinned Island apps (`pinInIsland`) and live transient running apps.
    /// Pinned Island apps preserve their exact fixed user order and never jump when apps launch or quit.
    public static let recommendedExcludedApps: [(bundleID: String, displayName: String)] = [
        ("com.figma.Desktop", "Figma"),
        ("org.blenderfoundation.blender", "Blender"),
        ("tv.parsec.www", "Parsec"),
        ("com.moonlight-stream.Moonlight", "Moonlight"),
        ("com.parallels.desktop.console", "Parallels Desktop"),
        ("com.vmware.fusion", "VMware Fusion")
    ]

    public static func isAppExcluded(bundleID: String?, excludedBundleIDs: [String]) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != "com.iring.mac"
        else { return false }
        let lowered = raw.lowercased()
        return excludedBundleIDs.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered }
    }

    public static func composeIslandApps(
        pinnedApps: [StageAppItem],
        runningRegularApps: [StageAppItem],
        runningBundleIDs: Set<String>,
        ignoredRunningBundleIDs: Set<String>,
        sourceMode: AppListSourceMode
    ) -> (
        pinned: [StageAppItem],
        transientRunning: [StageAppItem],
        all: [StageAppItem]
    ) {
        let islandPinned = pinnedApps.filter(\.pinInIsland)
        let islandPinnedIDs = Set(islandPinned.map(\.bundleIdentifier))
        let transient = runningRegularApps.filter {
            !islandPinnedIDs.contains($0.bundleIdentifier) && !ignoredRunningBundleIDs.contains($0.bundleIdentifier)
        }

        switch sourceMode {
        case .pinnedOnly:
            return (islandPinned, [], islandPinned)
        case .pinnedAndRunning:
            return (islandPinned, transient, islandPinned + transient)
        case .runningOnly:
            let runningPinned = islandPinned.filter { runningBundleIDs.contains($0.bundleIdentifier) }
            let combined = runningPinned + transient
            if combined.isEmpty {
                return (islandPinned, [], islandPinned)
            }
            return (runningPinned, transient, combined)
        }
    }

    /// Deduplicates zones while preserving the user-defined ordering.
    public static func sanitizedZones(_ zones: [DockAppZone]) -> [DockAppZone] {
        var seen = Set<DockAppZone>()
        return zones.filter { seen.insert($0).inserted }
    }

    public static func partitionCursorZoneGroups(
        _ groups: [IslandZoneGroup],
        layoutStyle: FloatingIslandLayoutStyle = .dualRow
    ) -> (
        runningGroups: [IslandZoneGroup],
        runningApps: [StageAppItem],
        stoppedApps: [StageAppItem],
        isDualRow: Bool
    ) {
        let runningGroups = groups.filter { $0.zone != .pinnedStopped }
        let runningApps = runningGroups.flatMap(\.apps)
        let stoppedApps = groups.filter { $0.zone == .pinnedStopped }.flatMap(\.apps)
        let isDualRow = (layoutStyle == .dualRow) && !runningApps.isEmpty && !stoppedApps.isEmpty
        return (runningGroups, runningApps, stoppedApps, isDualRow)
    }

    /// Composes ordered, mutually exclusive app groups for Edge Dynamic Island or Cursor Island.
    public static func composeIslandZoneGroups(
        pinnedApps: [StageAppItem],
        runningRegularApps: [StageAppItem],
        runningBundleIDs: Set<String>,
        ignoredRunningBundleIDs: Set<String>,
        zones: [DockAppZone]
    ) -> (
        groups: [IslandZoneGroup],
        all: [StageAppItem]
    ) {
        let orderedZones = sanitizedZones(zones)
        let pinnedIDs = Set(pinnedApps.map(\.bundleIdentifier))
        let stoppedPinned = pinnedApps.filter { !runningBundleIDs.contains($0.bundleIdentifier) }
        let runningPinned = pinnedApps.filter { runningBundleIDs.contains($0.bundleIdentifier) }
        let transient = runningRegularApps.filter { item in
            !pinnedIDs.contains(item.bundleIdentifier)
                && !ignoredRunningBundleIDs.contains(item.bundleIdentifier)
        }

        var groups: [IslandZoneGroup] = []
        var all: [StageAppItem] = []
        for zone in orderedZones {
            let items: [StageAppItem]
            switch zone {
            case .pinnedStopped:
                items = stoppedPinned
            case .pinnedRunning:
                items = runningPinned
            case .transientRunning:
                items = transient
            case .customEdge:
                items = pinnedApps
            }
            guard !items.isEmpty else { continue }
            groups.append(IslandZoneGroup(zone: zone, apps: items))
            all.append(contentsOf: items)
        }
        return (groups: groups, all: all)
    }

    /// Composes Loop Radial Ring items using the independent Ring membership (`pinInRing`) and `ringAppOrder`.
    public static func composeRadialApps(
        pinnedApps: [StageAppItem],
        ringAppOrder: [String],
        runningRegularApps: [StageAppItem],
        runningBundleIDs: Set<String>,
        ignoredRunningBundleIDs: Set<String>,
        contentMode: RadialAppContentMode,
        orderMode: RadialAppOrderMode,
        maxAppCount: Int = 10,
        usageCounts: [String: Int] = [:],
        lastUsedTimestamps: [String: Double] = [:]
    ) -> [StageAppItem] {
        _ = runningRegularApps
        _ = ignoredRunningBundleIDs
        _ = maxAppCount
        let ringPinned = resolvedRingPinnedApps(pinnedApps: pinnedApps, ringAppOrder: ringAppOrder)

        let base: [StageAppItem]
        switch contentMode {
        case .pinnedAll:
            base = ringPinned
        case .pinnedRunning:
            let runningPool = ringPinned.filter { runningBundleIDs.contains($0.bundleIdentifier) }
            base = runningPool.isEmpty ? ringPinned : runningPool
        }

        switch orderMode {
        case .addedOrder:
            return base
        case .frequentFirst:
            return sortedFrequentFirst(
                Array(base.enumerated()),
                runningBundleIDs: runningBundleIDs,
                usageCounts: usageCounts,
                lastUsedTimestamps: lastUsedTimestamps
            )
        }
    }

    /// Composes the full DIY Ring list for the visual ring editor, always keeping all pinned apps
    /// visible while matching the active `orderMode` and `contentMode` ordering.
    public static func composeRingEditorApps(
        pinnedApps: [StageAppItem],
        ringAppOrder: [String],
        runningBundleIDs: Set<String>,
        contentMode: RadialAppContentMode,
        orderMode: RadialAppOrderMode,
        usageCounts: [String: Int] = [:],
        lastUsedTimestamps: [String: Double] = [:]
    ) -> [StageAppItem] {
        let ringPinned = resolvedRingPinnedApps(pinnedApps: pinnedApps, ringAppOrder: ringAppOrder)
        switch orderMode {
        case .addedOrder:
            return ringPinned
        case .frequentFirst:
            if contentMode == .pinnedRunning {
                let runningPool = ringPinned.enumerated().filter { runningBundleIDs.contains($0.element.bundleIdentifier) }
                let stoppedPool = ringPinned.enumerated().filter { !runningBundleIDs.contains($0.element.bundleIdentifier) }
                let sortedRunning = sortedFrequentFirst(
                    runningPool,
                    runningBundleIDs: runningBundleIDs,
                    usageCounts: usageCounts,
                    lastUsedTimestamps: lastUsedTimestamps
                )
                let sortedStopped = sortedFrequentFirst(
                    stoppedPool,
                    runningBundleIDs: runningBundleIDs,
                    usageCounts: usageCounts,
                    lastUsedTimestamps: lastUsedTimestamps
                )
                return sortedRunning + sortedStopped
            }
            return sortedFrequentFirst(
                Array(ringPinned.enumerated()),
                runningBundleIDs: runningBundleIDs,
                usageCounts: usageCounts,
                lastUsedTimestamps: lastUsedTimestamps
            )
        }
    }

    public var isExpandedIslandVertical: Bool {
        switch islandExpandAxis {
        case .alongEdge: return islandPosition.isVertical
        case .perpendicular: return !islandPosition.isVertical
        }
    }

    public var clampedGlassOpacity: Double {
        min(1.0, max(0.0, glassOpacity))
    }

    public static func derivedGlassStyle(forOpacity opacity: Double) -> AppleGlassStyle {
        let v = min(1.0, max(0.0, opacity))
        if v < 0.35 { return .clear }
        if v < 0.72 { return .regular }
        return .frosted
    }

    public static func glassLayerOpacities(
        forFrost frost: Double
    ) -> (clearBlur: Double, regularBlur: Double, tintVeil: Double) {
        let f = min(1.0, max(0.0, frost))
        let clearBlur = f <= 0.005 ? 0.0 : min(1.0, pow(f / 0.55, 1.15))
        let regularBlur = f <= 0.50 ? 0.0 : min(1.0, (f - 0.50) / 0.45)
        let tintVeil = f <= 0.005 ? 0.0 : pow(f, 1.45)
        return (clearBlur, regularBlur, tintVeil)
    }

    public struct GlassRimMetrics: Equatable, Sendable {
        public let bevelWidth: Double
        public let bevelBlur: Double
        public let bevelPeakAlpha: Double
        public let bevelMidAlpha: Double
        public let specularPeakAlpha: Double
        public let specularMidAlpha: Double
        public let outerContactAlpha: Double
    }

    public static func glassRimMetrics(forFrost frost: Double, isDark: Bool) -> GlassRimMetrics {
        let f = min(1.0, max(0.0, frost))
        let bevelWidth = 3.2 + f * 1.4
        let bevelBlur = 1.6 + f * 1.2
        if isDark {
            return GlassRimMetrics(
                bevelWidth: bevelWidth,
                bevelBlur: bevelBlur,
                bevelPeakAlpha: 0.20 + f * 0.10,
                bevelMidAlpha: 0.03 + f * 0.06,
                specularPeakAlpha: 0.44 - f * 0.10,
                specularMidAlpha: 0.04 + f * 0.08,
                outerContactAlpha: 0.46 - f * 0.14
            )
        } else {
            return GlassRimMetrics(
                bevelWidth: bevelWidth,
                bevelBlur: bevelBlur,
                bevelPeakAlpha: 0.42 + f * 0.12,
                bevelMidAlpha: 0.08 + f * 0.16,
                specularPeakAlpha: 0.82 - f * 0.22,
                specularMidAlpha: 0.08 + f * 0.16,
                outerContactAlpha: 0.24 - f * 0.12
            )
        }
    }

    public struct RingGlassMetrics: Equatable, Sendable {
        /// Opacity of the behind-window blur.
        public let blurAlpha: Double
        /// Opacity of the ring's own body color.
        public let tintAlpha: Double
        /// Opacity of the selected sector's color.
        public let wedgeAlpha: Double
        public let isClearGlass: Bool
    }

    /// Ring body for the current settings. With `ringFollowsGlassClarity` it uses the same curve as the Dock and
    /// the top snap bar. At full frost it matches the solid look.
    public func ringGlassMetrics(isDark: Bool, reduceTransparency: Bool = false) -> RingGlassMetrics {
        guard ringFollowsGlassClarity, !reduceTransparency else {
            let blur: Double = switch glassStyle {
            case .clear: max(0.42, 0.42 + glassOpacity * 0.75)
            case .regular: max(0.55, 0.58 + glassOpacity * 0.60)
            case .frosted: max(0.72, 0.74 + glassOpacity * 0.36)
            }
            return RingGlassMetrics(
                blurAlpha: min(1.0, blur),
                tintAlpha: isDark ? 0.76 + glassOpacity * 0.20 : 0.80 + glassOpacity * 0.18,
                wedgeAlpha: 1.0,
                isClearGlass: false
            )
        }
        let layers = Self.glassLayerOpacities(forFrost: clampedGlassOpacity)
        return RingGlassMetrics(
            blurAlpha: layers.clearBlur,
            tintAlpha: isDark ? 0.12 + layers.tintVeil * 0.84 : 0.10 + layers.tintVeil * 0.88,
            wedgeAlpha: 0.72 + clampedGlassOpacity * 0.28,
            isClearGlass: true
        )
    }

    public struct GlassSurfaceResolvedMetrics: Equatable, Sendable {
        public let usesBlurBackdrop: Bool
        public let isOpaqueFallback: Bool
        public let clearBlurOpacity: Double
        public let regularBlurOpacity: Double
        public let legacyBlurAlpha: Double
        public let lightVeilTop: Double
        public let lightVeilMid: Double
        public let lightVeilBottom: Double
        public let darkTintVeil: Double
        public let outerBorderOpacity: Double
        public let outerBorderWidth: Double
        public let bevelPeakAlpha: Double
        public let bevelMidAlpha: Double
        public let bevelWidth: Double
        public let bevelBlur: Double
        public let specularPeakAlpha: Double
        public let specularMidAlpha: Double
    }

    public static func resolvedGlassSurfaceMetrics(
        theme: DynamicIslandTheme,
        frost: Double,
        isDark: Bool,
        isCompanion: Bool = false,
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false
    ) -> GlassSurfaceResolvedMetrics {
        let clampedFrost = min(1.0, max(0.0, frost))
        let layers = glassLayerOpacities(forFrost: clampedFrost)
        let rim = glassRimMetrics(forFrost: clampedFrost, isDark: isDark)

        if theme == .obsidian {
            let borderAlpha = increaseContrast ? 0.34 : (reduceTransparency ? 0.22 : 0.14)
            let borderWidth = increaseContrast ? 1.15 : 0.75
            return GlassSurfaceResolvedMetrics(
                usesBlurBackdrop: false,
                isOpaqueFallback: true,
                clearBlurOpacity: 0,
                regularBlurOpacity: 0,
                legacyBlurAlpha: 0,
                lightVeilTop: 0,
                lightVeilMid: 0,
                lightVeilBottom: 0,
                darkTintVeil: 0,
                outerBorderOpacity: borderAlpha,
                outerBorderWidth: borderWidth,
                bevelPeakAlpha: 0,
                bevelMidAlpha: 0,
                bevelWidth: 0,
                bevelBlur: 0,
                specularPeakAlpha: 0,
                specularMidAlpha: 0
            )
        }

        let usesBlur = !reduceTransparency
        let contrastBoost = increaseContrast ? 0.10 : 0.0
        let companionLightLift = isCompanion ? 0.12 : 0.0
        let companionDarkLift = isCompanion ? 0.08 : 0.0

        let lightTop = min(0.92, (isCompanion ? 0.26 : 0.14) + layers.tintVeil * 0.46 + companionLightLift * 0.25 + contrastBoost)
        let lightMid = min(0.86, (isCompanion ? 0.16 : 0.05) + layers.tintVeil * 0.28 + companionLightLift * 0.25 + contrastBoost)
        let lightBottom = min(0.90, (isCompanion ? 0.22 : 0.11) + layers.tintVeil * 0.36 + companionLightLift * 0.25 + contrastBoost)
        let darkVeil = min(0.92, layers.tintVeil + companionDarkLift + contrastBoost)

        let outerAlpha: Double = if increaseContrast {
            isDark ? 0.38 : 0.28
        } else if reduceTransparency {
            isDark ? 0.24 : 0.18
        } else {
            rim.outerContactAlpha
        }
        let outerWidth = increaseContrast ? 1.15 : (reduceTransparency ? 0.9 : 0.6)

        return GlassSurfaceResolvedMetrics(
            usesBlurBackdrop: usesBlur,
            isOpaqueFallback: reduceTransparency,
            clearBlurOpacity: usesBlur ? layers.clearBlur : 0,
            regularBlurOpacity: usesBlur ? layers.regularBlur : 0,
            legacyBlurAlpha: usesBlur ? (layers.clearBlur * 0.55 + layers.regularBlur * 0.45) : 0,
            lightVeilTop: lightTop,
            lightVeilMid: lightMid,
            lightVeilBottom: lightBottom,
            darkTintVeil: darkVeil,
            outerBorderOpacity: outerAlpha,
            outerBorderWidth: outerWidth,
            bevelPeakAlpha: rim.bevelPeakAlpha,
            bevelMidAlpha: rim.bevelMidAlpha,
            bevelWidth: rim.bevelWidth,
            bevelBlur: rim.bevelBlur,
            specularPeakAlpha: rim.specularPeakAlpha,
            specularMidAlpha: rim.specularMidAlpha
        )
    }

    public mutating func syncLegacyMultiScreenPolicy() {
        if pullCrossScreenAppsToIsland {
            multiScreenAppPolicy = .followDockScreen
        } else if autoFitWindowOnSwitch {
            multiScreenAppPolicy = .smartKeepOtherScreen
        } else {
            multiScreenAppPolicy = .keepOriginalScreen
        }
    }

    public var isMinimalMotionPreset: Bool {
        radialParticleStyle == .off
            && !radialParticleEffects
            && magnificationScale <= 1.01
            && !animateOpeningApps
            && appearAnimationStyle == .flash
            && !smoothWindowTransitions
            && !cursorIslandSoundEffects
            && (islandAnimationSpeed == .instant || islandAnimationSpeed == .fast)
            && (ringAnimationSpeed == .instant || ringAnimationSpeed == .fast)
    }

    public var isCleanModePreset: Bool {
        isMinimalMotionPreset
    }

    public var isVividMotionPreset: Bool {
        radialParticleStyle != .off
            && radialParticleEffects
            && magnificationScale > 1.01
            && animateOpeningApps
            && appearAnimationStyle == .roll
            && smoothWindowTransitions
            && cursorIslandSoundEffects
    }

    public var preferredAnimationSpeed: AnimationSpeedPreset {
        animationSpeed.isInstant ? lastAnimationSpeed : animationSpeed
    }

    public mutating func setAnimationsEnabled(_ enabled: Bool) {
        setUnifiedAnimationSpeed(enabled ? preferredAnimationSpeed : .instant)
    }

    public mutating func setUnifiedAnimationSpeed(_ speed: AnimationSpeedPreset) {
        if speed.isInstant { lastAnimationSpeed = preferredAnimationSpeed }
        animationSpeed = speed
        islandAnimationSpeed = speed
        ringAnimationSpeed = speed
    }

    public mutating func applyMinimalMotionPreset() {
        radialParticleStyle = .off
        radialParticleEffects = false
        magnificationScale = 1.0
        animateOpeningApps = false
        appearAnimationStyle = .flash
        smoothWindowTransitions = false
        cursorIslandSoundEffects = false
        setUnifiedAnimationSpeed(.fast)
    }

    public mutating func applyCleanModePreset() {
        applyMinimalMotionPreset()
    }

    public mutating func applyVividMotionPreset() {
        radialParticleStyle = .starlightConfetti
        radialParticleEffects = true
        magnificationScale = 1.42
        animateOpeningApps = true
        appearAnimationStyle = .roll
        smoothWindowTransitions = true
        cursorIslandSoundEffects = true
        setUnifiedAnimationSpeed(.smooth)
    }

    public var effectiveIndicatorSize: Double {
        if autoScaleIndicator {
            return min(5.8, max(3.2, (iconSize * 0.105 * 2.0).rounded() / 2.0))
        }
        return indicatorSize
    }

    public static func magnificationFactor(distance: CGFloat, iconSize: CGFloat, maxScale: CGFloat) -> CGFloat {
        guard maxScale > 1.01 else { return 1.0 }
        let clamped = min(maxScale, max(1.0, maxScale))
        let radius = max(iconSize * 2.35, 96)
        guard distance < radius else { return 1.0 }
        let wave = 0.5 * (1.0 + cos((distance / radius) * .pi))
        return 1.0 + (clamped - 1.0) * wave
    }

    public init() {}

    @discardableResult
    public mutating func migrateIfNeeded() -> Bool {
        guard settingsVersion < Self.currentSettingsVersion else { return false }
        if settingsVersion < 3 {
            // v3: standalone split triggers default to None; Option+Tab is the universal default split trigger.
            splitKeyboardMode = .disabled
            splitMouseTrigger = .disabled
            splitRingHotkeyEnabled = false
            splitRingShortcut = nil
        }
        if settingsVersion < 4 {
            // v4: Option+Space becomes Cursor Island by default; Toggle Dynamic Island defaults to None unless customized.
            if customToggleShortcut == .optionSpace {
                customToggleShortcut = nil
                toggleHotkey = .disabled
            } else if customToggleShortcut == nil && toggleHotkey == .optionSpace {
                toggleHotkey = .disabled
            }
            cursorIslandEnabled = true
            if cursorIslandShortcut == nil {
                cursorIslandShortcut = .optionSpace
            }
        }
        if settingsVersion < 5 {
            // v5: Cursor Island enables unlaunched pinned apps out-of-the-box in 2-row layered layout; Edge Island stays untouched.
            if cursorIslandEnabled && cursorIslandZones == [.pinnedRunning, .transientRunning] {
                cursorIslandZones = [.pinnedRunning, .transientRunning, .pinnedStopped]
                syncLegacyIslandSourcesFromZones()
            }
        }
        settingsVersion = Self.currentSettingsVersion
        return true
    }

    private enum LegacyAppLayerKeys: String, CodingKey {
        case radialAppSource
        case showInactiveAppsInRing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .settingsVersion) ?? 2
        self.settingsVersion = decodedVersion
        self.dockShape = try c.decodeIfPresent(DockShapeMode.self, forKey: .dockShape) ?? (decodedVersion >= 5 ? .radialOnly : .dynamicIsland)
        self.dockPosition = try c.decodeIfPresent(DockEdgePosition.self, forKey: .dockPosition) ?? .bottom
        self.iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? 44
        self.dockWidth = try c.decodeIfPresent(Double.self, forKey: .dockWidth) ?? 64
        self.customDockHeight = try c.decodeIfPresent(Double.self, forKey: .customDockHeight)
        self.horizontalDockHeight = try c.decodeIfPresent(Double.self, forKey: .horizontalDockHeight) ?? 64
        self.customHorizontalDockWidth = try c.decodeIfPresent(Double.self, forKey: .customHorizontalDockWidth)
        self.circularDockDiameter = try c.decodeIfPresent(Double.self, forKey: .circularDockDiameter) ?? 196
        self.magnificationScale = try c.decodeIfPresent(Double.self, forKey: .magnificationScale) ?? 1.42
        self.iconSpacing = try c.decodeIfPresent(Double.self, forKey: .iconSpacing) ?? 6
        self.dockGap = try c.decodeIfPresent(Double.self, forKey: .dockGap) ?? 10
        self.outerMargin = try c.decodeIfPresent(Double.self, forKey: .outerMargin) ?? 8
        self.splitGap = try c.decodeIfPresent(Double.self, forKey: .splitGap) ?? 8
        self.matchWindowHeight = try c.decodeIfPresent(Bool.self, forKey: .matchWindowHeight) ?? false
        self.autoHideDock = try c.decodeIfPresent(Bool.self, forKey: .autoHideDock) ?? false
        self.animateOpeningApps = try c.decodeIfPresent(Bool.self, forKey: .animateOpeningApps) ?? true
        self.autoScaleIndicator = try c.decodeIfPresent(Bool.self, forKey: .autoScaleIndicator) ?? true
        self.dynamicIslandPinned = try c.decodeIfPresent(Bool.self, forKey: .dynamicIslandPinned) ?? false
        self.dynamicIslandTheme = try c.decodeIfPresent(DynamicIslandTheme.self, forKey: .dynamicIslandTheme) ?? .obsidian
        self.appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        self.islandPosition = try c.decodeIfPresent(DockEdgePosition.self, forKey: .islandPosition) ?? .top
        self.islandPlacement = (try? c.decodeIfPresent(IslandPlacement.self, forKey: .islandPlacement)) ?? nil
        self.islandExpandAxis = try c.decodeIfPresent(IslandExpandAxis.self, forKey: .islandExpandAxis) ?? .alongEdge
        self.islandCustomWidth = try c.decodeIfPresent(Double.self, forKey: .islandCustomWidth) ?? 0
        self.islandCustomHeight = try c.decodeIfPresent(Double.self, forKey: .islandCustomHeight) ?? 0
        self.islandContentPadding = try c.decodeIfPresent(Double.self, forKey: .islandContentPadding) ?? 18
        self.glassStyle = try c.decodeIfPresent(AppleGlassStyle.self, forKey: .glassStyle) ?? .clear
        self.glassOpacity = try c.decodeIfPresent(Double.self, forKey: .glassOpacity) ?? 0.18
        self.glassSpecularIntensity = try c.decodeIfPresent(Double.self, forKey: .glassSpecularIntensity) ?? 0.65
        self.ringFollowsGlassClarity = try c.decodeIfPresent(Bool.self, forKey: .ringFollowsGlassClarity) ?? false
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        self.followActiveScreen = try c.decodeIfPresent(Bool.self, forKey: .followActiveScreen) ?? false
        self.radialTrigger = try c.decodeIfPresent(RadialTriggerMode.self, forKey: .radialTrigger) ?? .middleClickDrag
        self.radialRingDiameter = try c.decodeIfPresent(Double.self, forKey: .radialRingDiameter) ?? 300
        self.radialIconSize = try c.decodeIfPresent(Double.self, forKey: .radialIconSize) ?? 46
        self.radialStyle = try c.decodeIfPresent(LoopRadialStyle.self, forKey: .radialStyle) ?? .classicTahoe
        self.radialTheme = try c.decodeIfPresent(LoopAccentTheme.self, forKey: .radialTheme) ?? .ocean
        self.customRingColorHex = try c.decodeIfPresent(String.self, forKey: .customRingColorHex) ?? "#0071EC"
        self.ringColorDepth = try c.decodeIfPresent(Double.self, forKey: .ringColorDepth) ?? 0.85
        self.radialThickness = try c.decodeIfPresent(Double.self, forKey: .radialThickness) ?? 32
        self.radialCornerRatio = try c.decodeIfPresent(Double.self, forKey: .radialCornerRatio) ?? 1.0
        let legacyParticleEffects = try c.decodeIfPresent(Bool.self, forKey: .radialParticleEffects) ?? true
        self.radialParticleEffects = legacyParticleEffects
        self.radialParticleStyle = try c.decodeIfPresent(LoopParticleStyle.self, forKey: .radialParticleStyle)
            ?? (legacyParticleEffects ? .starlightConfetti : .off)
        self.previewBorderThickness = try c.decodeIfPresent(Double.self, forKey: .previewBorderThickness) ?? 5.5
        self.previewCornerRadius = try c.decodeIfPresent(Double.self, forKey: .previewCornerRadius) ?? 16
        self.smartZOrder = try c.decodeIfPresent(Bool.self, forKey: .smartZOrder) ?? true
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.hideMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .hideMenuBarIcon) ?? false
        let legacySpeed = try c.decodeIfPresent(AnimationSpeedPreset.self, forKey: .animationSpeed) ?? .smooth
        self.animationSpeed = legacySpeed
        let savedSpeed = try c.decodeIfPresent(AnimationSpeedPreset.self, forKey: .lastAnimationSpeed) ?? .smooth
        self.lastAnimationSpeed = savedSpeed.isInstant ? .smooth : savedSpeed
        self.islandAnimationSpeed = try c.decodeIfPresent(AnimationSpeedPreset.self, forKey: .islandAnimationSpeed) ?? legacySpeed
        self.ringAnimationSpeed = try c.decodeIfPresent(AnimationSpeedPreset.self, forKey: .ringAnimationSpeed) ?? legacySpeed
        self.appearAnimationStyle = try c.decodeIfPresent(AppearAnimationStyle.self, forKey: .appearAnimationStyle) ?? .roll
        self.smoothWindowTransitions = try c.decodeIfPresent(Bool.self, forKey: .smoothWindowTransitions) ?? true
        self.includePadding = try c.decodeIfPresent(Bool.self, forKey: .includePadding) ?? true
        self.showRadialPreview = try c.decodeIfPresent(Bool.self, forKey: .showRadialPreview) ?? true
        self.radialHapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .radialHapticsEnabled) ?? true
        self.useScreenWithCursor = try c.decodeIfPresent(Bool.self, forKey: .useScreenWithCursor) ?? true
        self.moveCursorWithWindow = try c.decodeIfPresent(Bool.self, forKey: .moveCursorWithWindow) ?? false
        let decodedLegacyPolicy = try c.decodeIfPresent(MultiScreenAppPolicy.self, forKey: .multiScreenAppPolicy) ?? .keepOriginalScreen
        self.multiScreenAppPolicy = decodedLegacyPolicy
        self.autoFitWindowOnSwitch = try c.decodeIfPresent(Bool.self, forKey: .autoFitWindowOnSwitch)
            ?? (decodedLegacyPolicy != .keepOriginalScreen)
        self.pullCrossScreenAppsToIsland = try c.decodeIfPresent(Bool.self, forKey: .pullCrossScreenAppsToIsland)
            ?? (decodedLegacyPolicy == .followDockScreen)
        self.quickQuitKey = try c.decodeIfPresent(String.self, forKey: .quickQuitKey) ?? "Q"
        self.toggleHotkey = try c.decodeIfPresent(ToggleHotkeyPreset.self, forKey: .toggleHotkey)
            ?? (decodedVersion >= 4 ? .disabled : .optionSpace)
        self.customToggleShortcut = try c.decodeIfPresent(CustomKeyCombo.self, forKey: .customToggleShortcut)
        self.cursorIslandEnabled = try c.decodeIfPresent(Bool.self, forKey: .cursorIslandEnabled) ?? true
        self.cursorShortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .cursorShortcutEnabled) ?? true
        self.cursorIslandShortcut = try c.decodeIfPresent(CustomKeyCombo.self, forKey: .cursorIslandShortcut) ?? .optionSpace
        self.cursorIslandSoundEffects = try c.decodeIfPresent(Bool.self, forKey: .cursorIslandSoundEffects) ?? true
        self.moveScreenShortcutEnabled = try c.decodeIfPresent(Bool.self, forKey: .moveScreenShortcutEnabled) ?? true
        self.customMoveScreenShortcut = try c.decodeIfPresent(CustomKeyCombo.self, forKey: .customMoveScreenShortcut)
        self.radialKeyboardMode = try c.decodeIfPresent(RadialKeyboardTriggerMode.self, forKey: .radialKeyboardMode) ?? .modifierHold
        self.radialKeyboardShortcut = try c.decodeIfPresent(CustomKeyCombo.self, forKey: .radialKeyboardShortcut) ?? .optionQ
        self.splitRingHotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .splitRingHotkeyEnabled) ?? false
        self.splitRingShortcut = try c.decodeIfPresent(CustomKeyCombo.self, forKey: .splitRingShortcut)
        self.radialModifierKey = try c.decodeIfPresent(RadialModifierKey.self, forKey: .radialModifierKey) ?? .leftOption
        self.splitKeyboardMode = try c.decodeIfPresent(RadialKeyboardTriggerMode.self, forKey: .splitKeyboardMode) ?? .disabled
        self.splitModifierKey = try c.decodeIfPresent(RadialModifierKey.self, forKey: .splitModifierKey) ?? .leftControl
        self.splitModifierDoubleTap = try c.decodeIfPresent(Bool.self, forKey: .splitModifierDoubleTap) ?? false
        self.radialCustomMouseButton = try c.decodeIfPresent(Int.self, forKey: .radialCustomMouseButton) ?? 3
        self.radialCustomMouseModifiers = try c.decodeIfPresent(UInt32.self, forKey: .radialCustomMouseModifiers) ?? 0
        self.splitMouseTrigger = try c.decodeIfPresent(SplitMouseTriggerMode.self, forKey: .splitMouseTrigger) ?? .disabled
        self.splitCustomMouseButton = try c.decodeIfPresent(Int.self, forKey: .splitCustomMouseButton) ?? 2
        self.splitCustomMouseModifiers = try c.decodeIfPresent(UInt32.self, forKey: .splitCustomMouseModifiers) ?? CustomKeyCombo.modOption
        self.mouseChordAction = try c.decodeIfPresent(MouseChordAction.self, forKey: .mouseChordAction) ?? .cursorIsland
        self.cursorIslandMouseTrigger = try c.decodeIfPresent(SplitMouseTriggerMode.self, forKey: .cursorIslandMouseTrigger) ?? .disabled
        self.cursorIslandCustomMouseButton = try c.decodeIfPresent(Int.self, forKey: .cursorIslandCustomMouseButton) ?? 3
        self.cursorIslandCustomMouseModifiers = try c.decodeIfPresent(UInt32.self, forKey: .cursorIslandCustomMouseModifiers) ?? 0
        if let decodedInputMode = try c.decodeIfPresent(InputControlMode.self, forKey: .inputControlMode) {
            self.inputControlMode = decodedInputMode
        } else if self.radialKeyboardMode == .disabled && self.splitKeyboardMode == .disabled && self.radialTrigger != .disabled {
            self.inputControlMode = .mouse
        } else {
            self.inputControlMode = .trackpad
        }
        self.optionKeyboardRole = try c.decodeIfPresent(OptionKeyboardRole.self, forKey: .optionKeyboardRole) ?? .holdAppTabSplit
        let decodedResizeMod = try c.decodeIfPresent(RingResizeModifier.self, forKey: .ringResizeModifier) ?? .command
        self.ringResizeModifier = decodedResizeMod
        self.ringScrollResizeEnabled = try c.decodeIfPresent(Bool.self, forKey: .ringScrollResizeEnabled)
            ?? (decodedResizeMod != .disabled)
        self.ringResizeFingers = (try? c.decodeIfPresent(RingGestureFingers.self, forKey: .ringResizeFingers)) ?? .two
        self.ringSplitSwipe = (try? c.decodeIfPresent(RingGestureFingers.self, forKey: .ringSplitSwipe)) ?? .two
        self.numberSwitchModifier = try c.decodeIfPresent(NumberSwitchModifier.self, forKey: .numberSwitchModifier) ?? .disabled
        let decodedCustomNumMods = try c.decodeIfPresent(UInt32.self, forKey: .customNumberSwitchModifiers) ?? CustomKeyCombo.modCommand
        self.customNumberSwitchModifiers = decodedCustomNumMods != 0 ? decodedCustomNumMods : CustomKeyCombo.modCommand
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.scrollWheelSwitchesApp = try c.decodeIfPresent(Bool.self, forKey: .scrollWheelSwitchesApp) ?? false
        // New key; older configs start on .browse (the old always-switch flag caused accidental
        // switches while scrolling to the end of the tray).
        self.scrollWheelBehavior = try c.decodeIfPresent(ScrollWheelBehavior.self, forKey: .scrollWheelBehavior) ?? .browse
        self.radialAppOrderMode = try c.decodeIfPresent(RadialAppOrderMode.self, forKey: .radialAppOrderMode) ?? .addedOrder
        self.islandAppSource = try c.decodeIfPresent(AppListSourceMode.self, forKey: .islandAppSource) ?? .pinnedAndRunning
        let legacyCursorDefault: AppListSourceMode = (self.dockShape == .radialOnly)
            ? self.islandAppSource
            : (decodedVersion >= 5 ? .pinnedAndRunning : .runningOnly)
        self.cursorIslandAppSource = try c.decodeIfPresent(AppListSourceMode.self, forKey: .cursorIslandAppSource)
            ?? legacyCursorDefault
        self.edgeAppList = try c.decodeIfPresent(DockAppList.self, forKey: .edgeAppList) ?? .shared
        self.customEdgeAppIDs = try c.decodeIfPresent([String].self, forKey: .customEdgeAppIDs)
        if let decodedEdgeZones = try c.decodeIfPresent([DockAppZone].self, forKey: .edgeIslandZones) {
            self.edgeIslandZones = Self.sanitizedZones(decodedEdgeZones)
        } else {
            self.edgeIslandZones = DockAppZone.defaultZones(for: self.islandAppSource)
        }
        if let decodedCursorZones = try c.decodeIfPresent([DockAppZone].self, forKey: .cursorIslandZones) {
            self.cursorIslandZones = Self.sanitizedZones(decodedCursorZones)
        } else {
            self.cursorIslandZones = DockAppZone.defaultZones(for: self.cursorIslandAppSource)
        }
        self.floatingIslandLayoutStyle = try c.decodeIfPresent(FloatingIslandLayoutStyle.self, forKey: .floatingIslandLayoutStyle) ?? .dualRow
        if let content = try c.decodeIfPresent(RadialAppContentMode.self, forKey: .radialAppContent) {
            self.radialAppContent = content
        } else {
            let legacy = try decoder.container(keyedBy: LegacyAppLayerKeys.self)
            let legacyShowInactive = try legacy.decodeIfPresent(Bool.self, forKey: .showInactiveAppsInRing)
            self.radialAppContent = (legacyShowInactive == false) ? .pinnedRunning : .pinnedAll
        }
        let decodedMaxRing = try c.decodeIfPresent(Int.self, forKey: .radialMaxAppCount) ?? 10
        self.radialMaxAppCount = min(16, max(6, decodedMaxRing))
        self.ignoredRunningBundleIDs = try c.decodeIfPresent([String].self, forKey: .ignoredRunningBundleIDs) ?? []
        self.excludedAppBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedAppBundleIDs) ?? []
        self.autoCheckForUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckForUpdates) ?? true
        self.indicatorStyle = try c.decodeIfPresent(IndicatorStyle.self, forKey: .indicatorStyle) ?? .dot
        self.indicatorColor = try c.decodeIfPresent(IndicatorColorPreset.self, forKey: .indicatorColor) ?? .classic
        self.indicatorSize = try c.decodeIfPresent(Double.self, forKey: .indicatorSize) ?? 4.5
        self.showInactiveIndicator = try c.decodeIfPresent(Bool.self, forKey: .showInactiveIndicator) ?? false
        self.showNotificationBadges = try c.decodeIfPresent(Bool.self, forKey: .showNotificationBadges) ?? true
        self.windowDragSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .windowDragSnapEnabled) ?? true
        self.windowDragSnapTopBarEnabled = try c.decodeIfPresent(Bool.self, forKey: .windowDragSnapTopBarEnabled) ?? true
        self.splitAutoFillEnabled = try c.decodeIfPresent(Bool.self, forKey: .splitAutoFillEnabled) ?? true
        let opensDock = try? decoder.container(keyedBy: RetiredKeys.self).decodeIfPresent(Bool.self, forKey: .splitOpensCursorDock)
        self.splitFillPicker = (try? c.decodeIfPresent(SplitFillPicker.self, forKey: .splitFillPicker))
            ?? (opensDock == true ? .cursorDock : .off)
        self.syncWithSystemDock = try c.decodeIfPresent(Bool.self, forKey: .syncWithSystemDock) ?? false
    }
}

public struct PersistedStageConfig: Codable, Equatable, Sendable {
    public var apps: [StageAppItem]
    public var ringAppOrder: [String]
    public var pinnedScreenID: String?
    public var customDockOriginQuartz: CodablePoint?
    public var lastActiveBundleID: String?
    public var settings: StageSettings
    public var appUsageCounts: [String: Int]
    public var appLastUsedTimestamps: [String: Double]

    public init(
        apps: [StageAppItem] = [],
        ringAppOrder: [String] = [],
        pinnedScreenID: String? = nil,
        customDockOriginQuartz: CodablePoint? = nil,
        lastActiveBundleID: String? = nil,
        settings: StageSettings = StageSettings(),
        appUsageCounts: [String: Int] = [:],
        appLastUsedTimestamps: [String: Double] = [:]
    ) {
        self.apps = apps
        self.ringAppOrder = ringAppOrder
        self.pinnedScreenID = pinnedScreenID
        self.customDockOriginQuartz = customDockOriginQuartz
        self.lastActiveBundleID = lastActiveBundleID
        self.settings = settings
        self.appUsageCounts = appUsageCounts
        self.appLastUsedTimestamps = appLastUsedTimestamps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apps = try c.decodeIfPresent([StageAppItem].self, forKey: .apps) ?? []
        self.ringAppOrder = try c.decodeIfPresent([String].self, forKey: .ringAppOrder) ?? []
        self.pinnedScreenID = try c.decodeIfPresent(String.self, forKey: .pinnedScreenID)
        self.customDockOriginQuartz = try c.decodeIfPresent(CodablePoint.self, forKey: .customDockOriginQuartz)
        self.lastActiveBundleID = try c.decodeIfPresent(String.self, forKey: .lastActiveBundleID)
        self.settings = try c.decodeIfPresent(StageSettings.self, forKey: .settings) ?? StageSettings()
        self.appUsageCounts = try c.decodeIfPresent([String: Int].self, forKey: .appUsageCounts) ?? [:]
        self.appLastUsedTimestamps = try c.decodeIfPresent([String: Double].self, forKey: .appLastUsedTimestamps) ?? [:]
    }
}
