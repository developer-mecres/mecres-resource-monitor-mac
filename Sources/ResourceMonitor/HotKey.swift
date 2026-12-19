// Control-Option-Command-M toggles click-through, so a click-through widget
// can always be grabbed again. Uses Carbon's RegisterEventHotKey, which
// needs no Accessibility permission.

import Carbon

@MainActor
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    static var action: (@MainActor () -> Void)?

    init(action: @escaping @MainActor () -> Void) {
        HotKey.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let cb: EventHandlerUPP = { _, _, _ in
            Task { @MainActor in HotKey.action?() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), cb, 1, &type, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x4D52_4D4E), id: 1) // "MRMN"
        // If another app owns this shortcut, registration fails and the
        // menu item still works.
        RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(cmdKey | optionKey | controlKey), id,
                            GetApplicationEventTarget(), 0, &ref)
    }
}
