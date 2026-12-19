import Carbon
import Foundation

/// Carbon global hotkey registration (reliable, zero Input Monitoring permission needed).
public final class GlobalHotkeyManager {

    public enum Action: Equatable {
        case toggleStage
        case cursorIslandToggle
        case moveToNextScreen
        case radialTriggerPressed
        case radialTriggerReleased
        case splitRingPressed
        case splitRingReleased
        case switchToSlot(Int) // 0-based index 0..8
    }

    private static let signature: OSType = 0x41495354 // "AIST"

    public private(set) var unavailable: Set<CustomKeyCombo> = []
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: Action] = [:]
    private var onAction: ((Action) -> Void)?

    public init() {}

    /// macOS exposes enabled system shortcuts, but not other apps' private bindings.
    @MainActor public static func systemShortcuts() -> Set<CustomKeyCombo> {
        var values: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&values) == noErr,
              let entries = values?.takeRetainedValue() as? [[String: NSNumber]] else { return [] }
        return Set(entries.compactMap { entry -> CustomKeyCombo? in
            guard entry[kHISymbolicHotKeyEnabled as String]?.boolValue == true,
                  let key = entry[kHISymbolicHotKeyCode as String]?.uint32Value, key < 128,
                  let flags = entry[kHISymbolicHotKeyModifiers as String]?.uint32Value else { return nil }
            var mods: UInt32 = 0
            if flags & UInt32(controlKey) != 0 { mods |= CustomKeyCombo.modControl }
            if flags & UInt32(optionKey) != 0 { mods |= CustomKeyCombo.modOption }
            if flags & UInt32(shiftKey) != 0 { mods |= CustomKeyCombo.modShift }
            if flags & UInt32(cmdKey) != 0 { mods |= CustomKeyCombo.modCommand }
            return CustomKeyCombo(keyCode: key, modifiers: mods)
        })
    }

    deinit {
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    public func configure(
        toggleShortcut: CustomKeyCombo?,
        cursorIslandShortcut: CustomKeyCombo? = nil,
        moveScreenShortcut: CustomKeyCombo?,
        radialShortcut: CustomKeyCombo?,
        splitRingShortcut: CustomKeyCombo? = nil,
        numberModifiers: UInt32?,
        handler: @escaping (Action) -> Void
    ) {
        self.onAction = handler
        installHandlerIfNeeded()
        unregisterAll()

        // 1. Toggle Stage Show / Hide (optional)
        if let toggle = toggleShortcut, toggle.isValidShortcut {
            register(
                id: 100,
                keyCode: toggle.keyCode,
                modifiers: toggle.modifiers,
                action: .toggleStage
            )
        }

        // 1b. Toggle / Summon Cursor Island at cursor
        if let cursorIsland = cursorIslandShortcut,
           cursorIsland.isValidShortcut,
           cursorIsland != toggleShortcut {
            register(
                id: 104,
                keyCode: cursorIsland.keyCode,
                modifiers: cursorIsland.modifiers,
                action: .cursorIslandToggle
            )
        }

        // 2. Move Stage to Next Screen
        if let moveScreenShortcut, moveScreenShortcut.isValidShortcut
            && moveScreenShortcut != toggleShortcut
            && moveScreenShortcut != cursorIslandShortcut {
            register(
                id: 101,
                keyCode: moveScreenShortcut.keyCode,
                modifiers: moveScreenShortcut.modifiers,
                action: .moveToNextScreen
            )
        }

        // 3. Optional Keyboard Shortcut for Loop Radial Switcher
        if let radial = radialShortcut,
           radial.isValidShortcut,
           radial != toggleShortcut,
           radial != cursorIslandShortcut,
           radial != moveScreenShortcut {
            register(
                id: 102,
                keyCode: radial.keyCode,
                modifiers: radial.modifiers,
                action: .radialTriggerPressed
            )
        }

        // 3b. Dedicated Loop Split Ring Hotkey
        if let split = splitRingShortcut,
           split.isValidShortcut,
           split != toggleShortcut,
           split != cursorIslandShortcut,
           split != moveScreenShortcut,
           split != radialShortcut {
            register(
                id: 103,
                keyCode: split.keyCode,
                modifiers: split.modifiers,
                action: .splitRingPressed
            )
        }

        // 4. Number-key Quick Switch (1..9)
        if let portableMods = numberModifiers, portableMods != 0 {
            for (index, keyCode) in CustomKeyCombo.numberKeyCodes.enumerated() {
                let combo = CustomKeyCombo(keyCode: keyCode, modifiers: portableMods)
                guard combo != toggleShortcut,
                      combo != cursorIslandShortcut,
                      combo != moveScreenShortcut,
                      combo != radialShortcut,
                      combo != splitRingShortcut
                else { continue }
                register(
                    id: UInt32(200 + index),
                    keyCode: keyCode,
                    modifiers: portableMods,
                    action: .switchToSlot(index)
                )
            }
        }
    }

    public func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        unavailable.removeAll()
        hotKeyRefs.removeAll()
        idToAction.removeAll()
    }

    private func carbonModifiers(from portable: UInt32) -> UInt32 {
        var result: UInt32 = 0
        if (portable & CustomKeyCombo.modControl) != 0 { result |= UInt32(controlKey) }
        if (portable & CustomKeyCombo.modOption) != 0 { result |= UInt32(optionKey) }
        if (portable & CustomKeyCombo.modShift) != 0 { result |= UInt32(shiftKey) }
        if (portable & CustomKeyCombo.modCommand) != 0 { result |= UInt32(cmdKey) }
        return result
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        let eventSpecs = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]

        let callback: EventHandlerUPP = { _, event, userData -> OSStatus in
            guard let event = event, let userData = userData else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == GlobalHotkeyManager.signature,
                  let registeredAction = manager.idToAction[hotKeyID.id]
            else {
                return OSStatus(eventNotHandledErr)
            }

            let kind = GetEventKind(event)
            if kind == UInt32(kEventHotKeyPressed) {
                DispatchQueue.main.async {
                    manager.onAction?(registeredAction)
                }
                return noErr
            } else if kind == UInt32(kEventHotKeyReleased) {
                if registeredAction == .radialTriggerPressed {
                    DispatchQueue.main.async {
                        manager.onAction?(.radialTriggerReleased)
                    }
                    return noErr
                } else if registeredAction == .splitRingPressed {
                    DispatchQueue.main.async {
                        manager.onAction?(.splitRingReleased)
                    }
                    return noErr
                }
            }
            return OSStatus(eventNotHandledErr)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = eventSpecs.withUnsafeBufferPointer { ptr in
            InstallEventHandler(
                GetApplicationEventTarget(),
                callback,
                ptr.count,
                ptr.baseAddress,
                selfPtr,
                &eventHandlerRef
            )
        }
        if installStatus != noErr {
            NSLog("[iRing] InstallEventHandler failed status=\(installStatus)")
        }
    }

    private func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, action: Action) {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            carbonModifiers(from: modifiers),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref = ref {
            hotKeyRefs[id] = ref
            idToAction[id] = action
        } else {
            unavailable.insert(CustomKeyCombo(keyCode: keyCode, modifiers: modifiers))
            NSLog("[iRing] Hotkey registration failed for id=\(id) status=\(status)")
        }
    }
}
