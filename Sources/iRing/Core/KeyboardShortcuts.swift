import Foundation

public enum ShortcutAction: String, CaseIterable, Sendable {
    case loop, cursorDock, split, edgeDock, moveScreen, numbers, quickQuit

    public var title: String {
        switch self {
        case .loop: return L10n.t("快捷圆环", "Loop")
        case .cursorDock: return L10n.t("光标 Dock", "Cursor Dock")
        case .split: return L10n.t("分屏环", "Split Ring")
        case .edgeDock: return L10n.t("显示或隐藏边缘 Dock", "Show or Hide Edge Dock")
        case .moveScreen: return L10n.t("移到下一块显示器", "Move to Next Display")
        case .quickQuit: return L10n.t("指向图标时退出应用", "Quit Hovered App")
        case .numbers: return L10n.t("数字键切换应用", "Switch Apps by Number")
        }
    }
}

public enum ShortcutBinding: Equatable, Sendable {
    case off
    case hold(RadialModifierKey)
    case key(CustomKeyCombo)
    case numbers(UInt32)

    public var label: String {
        switch self {
        case .off: return L10n.t("未设置", "Not Set")
        case .hold(let key): return L10n.t("长按 \(key.label)", "Hold \(key.label)")
        case .key(let combo): return combo == .optionSpace ? L10n.t("⌥ 空格", "⌥ Space") : combo.displayString
        case .numbers(let mods): return CustomKeyCombo.modifiersDisplayString(mods) + " 1–9"
        }
    }

    public var combinations: [CustomKeyCombo] {
        switch self {
        case .off, .hold: return []
        case .key(let combo): return [combo]
        case .numbers(let mods):
            return CustomKeyCombo.numberKeyCodes.map { CustomKeyCombo(keyCode: $0, modifiers: mods) }
        }
    }
}

extension StageSettings {
    private static let letterCodes: [String: Int] = {
        var codes: [String: Int] = [:]
        for code in 0...46 {
            let name = CustomKeyCombo.keyDisplayName(for: UInt32(code))
            if name.count == 1 && name.first?.isLetter == true { codes[name] = code }
        }
        return codes
    }()

    public var quickQuitCode: Int? { Self.letterCodes[quickQuitKey] }

    // Legacy configurations assign Option-Tab to whichever ring has no standalone trigger.
    public var optionTabAction: ShortcutAction? {
        guard ![effectiveToggleShortcut, effectiveCursorIslandShortcut, effectiveMoveScreenShortcut,
                activeRadialKeyboardShortcut, activeSplitRingShortcut].contains(.optionTab) else { return nil }
        switch optionKeyboardRole {
        case .holdAppTabSplit where splitKeyboardMode == .disabled: return .split
        case .holdSplitTabApp where radialKeyboardMode == .disabled: return .loop
        default: return nil
        }
    }

    public func binding(for action: ShortcutAction) -> ShortcutBinding {
        switch action {
        case .loop:
            if radialKeyboardMode == .modifierHold { return .hold(radialModifierKey) }
            if let combo = activeRadialKeyboardShortcut { return .key(combo) }
            return optionTabAction == .loop ? .key(.optionTab) : .off
        case .split:
            if splitKeyboardMode == .modifierHold { return .hold(splitModifierKey) }
            if let combo = activeSplitRingShortcut { return .key(combo) }
            return optionTabAction == .split ? .key(.optionTab) : .off
        case .cursorDock: return effectiveCursorIslandShortcut.map(ShortcutBinding.key) ?? .off
        case .edgeDock: return effectiveToggleShortcut.map(ShortcutBinding.key) ?? .off
        case .moveScreen: return effectiveMoveScreenShortcut.map(ShortcutBinding.key) ?? .off
        case .quickQuit:
            guard let code = quickQuitCode else { return .off }
            return .key(CustomKeyCombo(keyCode: UInt32(code), modifiers: 0))
        case .numbers: return effectiveNumberSwitchModifiers.map(ShortcutBinding.numbers) ?? .off
        }
    }

    public func conflict(for action: ShortcutAction, binding: ShortcutBinding) -> ShortcutAction? {
        ShortcutAction.allCases.first { other in
            guard other != action else { return false }
            let existing = self.binding(for: other)
            if case .hold(let a) = binding, case .hold(let b) = existing {
                return Self.modifierKeysConflict(a, b)
            }
            return existing.combinations.contains(where: binding.combinations.contains)
        }
    }

    /// Change only the selected action. A failed edit never displaces another binding.
    @discardableResult
    public mutating func setBinding(_ binding: ShortcutBinding, for action: ShortcutAction) -> Bool {
        if action == .quickQuit {
            switch binding {
            case .off: quickQuitKey = ""
            case .key(let key) where key.modifiers == 0 && Self.letterCodes[key.displayString] == Int(key.keyCode):
                quickQuitKey = key.displayString
            default: return false
            }
            return true
        }
        guard conflict(for: action, binding: binding) == nil,
              binding.combinations.allSatisfy(\.isValidShortcut) else { return false }
        switch (action, binding) {
        case (.loop, _), (.split, _):
            let mode: RadialKeyboardTriggerMode
            switch binding {
            case .off: mode = .disabled
            case .hold(let key):
                mode = .modifierHold
                if action == .loop { radialModifierKey = key } else { splitModifierKey = key }
            case .key(.optionTab):
                mode = .disabled
                optionKeyboardRole = action == .loop ? .holdSplitTabApp : .holdAppTabSplit
            case .key(let combo):
                mode = .keyCombo
                if action == .loop { radialKeyboardShortcut = combo } else { splitRingShortcut = combo }
            case .numbers: return false
            }
            if binding != .key(.optionTab) && optionKeyboardRole == (action == .loop ? .holdSplitTabApp : .holdAppTabSplit) {
                optionKeyboardRole = .disabled
            }
            if action == .loop { radialKeyboardMode = mode }
            else {
                splitKeyboardMode = mode
                splitRingHotkeyEnabled = mode == .keyCombo
            }
        case (.cursorDock, .off): cursorShortcutEnabled = false
        case (.cursorDock, .key(let combo)):
            cursorShortcutEnabled = true
            cursorIslandShortcut = combo
        case (.edgeDock, .off):
            toggleHotkey = .disabled
            customToggleShortcut = nil
        case (.edgeDock, .key(let combo)): customToggleShortcut = combo
        case (.moveScreen, .off): moveScreenShortcutEnabled = false
        case (.moveScreen, .key(let combo)):
            moveScreenShortcutEnabled = true
            customMoveScreenShortcut = combo
        case (.numbers, .off): numberSwitchModifier = .disabled
        case (.numbers, .numbers(let mods)):
            numberSwitchModifier = .custom
            customNumberSwitchModifiers = mods
        default: return false
        }
        return true
    }
}

public enum MouseShortcut: Equatable, Sendable {
    case off, chord
    case button(Int, UInt32)

    public static let middle = Self.button(2, 0)
    public static let optionMiddle = Self.button(2, CustomKeyCombo.modOption)
    public static let optionRight = Self.button(1, CustomKeyCombo.modOption)

    public var label: String {
        switch self {
        case .off: return L10n.t("未设置", "Not Set")
        case .chord: return L10n.t("环内右键", "Right-click in Loop")
        case .button(let number, let mods):
            let name: String
            switch number {
            case 1: name = L10n.t("右键", "Right")
            case 2: name = L10n.t("中键", "Middle")
            default: name = L10n.t("侧键 \(number + 1)", "Button \(number + 1)")
            }
            return mods == 0 ? name : CustomKeyCombo.modifiersDisplayString(mods) + " + " + name
        }
    }
}

extension StageSettings {
    public var supportsMouseChord: Bool {
        radialTrigger == .middleClickDrag || radialTrigger == .optionMiddleClick
            || (radialTrigger == .customMouse && radialCustomMouseButton != 1)
    }

    public func mouseBinding(for action: ShortcutAction) -> MouseShortcut {
        if action == .loop {
            switch radialTrigger {
            case .middleClickDrag: return .middle
            case .optionRightDrag: return .optionRight
            case .optionMiddleClick: return .optionMiddle
            case .customMouse: return .button(radialCustomMouseButton, radialCustomMouseModifiers)
            case .disabled: return .off
            }
        }
        let split = action == .split
        guard split || (action == .cursorDock && cursorIslandEnabled) else { return .off }
        switch split ? splitMouseTrigger : cursorIslandMouseTrigger {
        case .optionMiddle: return .optionMiddle
        case .optionRight: return .optionRight
        case .customMouse:
            return split ? .button(splitCustomMouseButton, splitCustomMouseModifiers)
                         : .button(cursorIslandCustomMouseButton, cursorIslandCustomMouseModifiers)
        case .disabled, .optionScroll:
            guard supportsMouseChord, mouseChordAction != .disabled else { return .off }
            let splitChord = mouseChordAction == .splitRing || !cursorIslandEnabled
            return splitChord == split ? .chord : .off
        }
    }

    public func mouseConflict(for action: ShortcutAction, binding: MouseShortcut) -> ShortcutAction? {
        guard binding != .off else { return nil }
        return [ShortcutAction.loop, .cursorDock, .split].first {
            $0 != action && mouseBinding(for: $0) == binding
        }
    }

    @discardableResult
    public mutating func setMouseBinding(_ binding: MouseShortcut, for action: ShortcutAction) -> Bool {
        guard mouseConflict(for: action, binding: binding) == nil else { return false }
        if action == .loop {
            switch binding {
            case .off: radialTrigger = .disabled
            case .middle: radialTrigger = .middleClickDrag
            case .optionMiddle: radialTrigger = .optionMiddleClick
            case .optionRight: radialTrigger = .optionRightDrag
            case .button(let number, let mods):
                radialTrigger = .customMouse
                radialCustomMouseButton = number
                radialCustomMouseModifiers = mods
            case .chord: return false
            }
            return true
        }
        guard action == .split || action == .cursorDock else { return false }
        let split = action == .split
        let chord: MouseChordAction = split ? .splitRing : .cursorIsland
        let trigger: SplitMouseTriggerMode
        switch binding {
        case .chord:
            guard supportsMouseChord else { return false }
            mouseChordAction = chord
            trigger = .disabled
        case .off: trigger = .disabled
        case .optionMiddle: trigger = .optionMiddle
        case .optionRight: trigger = .optionRight
        case .button(let number, let mods):
            trigger = .customMouse
            if split {
                splitCustomMouseButton = number
                splitCustomMouseModifiers = mods
            } else {
                cursorIslandCustomMouseButton = number
                cursorIslandCustomMouseModifiers = mods
            }
        }
        if binding != .chord && (mouseChordAction == chord || mouseBinding(for: action) == .chord) {
            mouseChordAction = .disabled
        }
        if split { splitMouseTrigger = trigger } else { cursorIslandMouseTrigger = trigger }
        return true
    }
}
