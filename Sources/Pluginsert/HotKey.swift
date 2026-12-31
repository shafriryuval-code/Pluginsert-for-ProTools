import Carbon.HIToolbox

/// Control-Option-Command-P from any app. Needs no permission. Pro Tools doesn't use this combination.
enum HotKey {
    static var pressed: (() -> Void)?
    private static var key: EventHotKeyRef?

    /// False when the combination is taken.
    static func register() -> Bool {
        guard key == nil else { return true }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.pressed?() }
            return noErr
        }, 1, &event, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x504C5547), id: 1)   // "PLUG"
        return RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey | cmdKey), id,
                                   GetApplicationEventTarget(), 0, &key) == noErr
    }
}
