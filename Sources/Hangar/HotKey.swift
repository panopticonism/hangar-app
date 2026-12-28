import AppKit
import Carbon.HIToolbox

/// The shortcut that opens Hangar from any app. A system hot key, like Spotlight's: it needs no
/// Accessibility permission and Hangar sees no other typing.
@MainActor
enum HotKey {
    static let choices: [(label: String, code: Int, modifiers: Int)] = [
        ("⇧⌥Space", kVK_Space, shiftKey | optionKey),
        ("⌥Space", kVK_Space, optionKey),
        ("⌃⌥H", kVK_ANSI_H, controlKey | optionKey),
        ("⇧⌘Space", kVK_Space, shiftKey | cmdKey),
    ]
    static var selected: Int {
        get { min(max(UserDefaults.standard.integer(forKey: "shortcut"), 0), choices.count - 1) }
        set { UserDefaults.standard.set(newValue, forKey: "shortcut") }
    }
    static var onPress: () -> Void = {}
    private(set) static var failed = false
    private static var ref: EventHotKeyRef?
    private static var handler: EventHandlerRef?

    static func register() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.onPress() } }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let k = choices[selected]
        failed = RegisterEventHotKey(UInt32(k.code), UInt32(k.modifiers), EventHotKeyID(signature: 0x484E_4752, id: 1),
                                     GetApplicationEventTarget(), 0, &ref) != noErr
    }
}
