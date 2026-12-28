import AppKit
import Carbon.HIToolbox

/// The shortcuts that open Hangar from any app, the second with what you've copied. System hot keys, like Spotlight's: they need no
/// Accessibility permission and Hangar sees no other typing.
@MainActor
enum HotKey {
    static let choices: [(label: String, code: Int, modifiers: Int)] = [
        ("⇧⌥Space", kVK_Space, shiftKey | optionKey),
        ("⌥Space", kVK_Space, optionKey),
        ("⌃⌥H", kVK_ANSI_H, controlKey | optionKey),
    ]
    static var selected: Int {
        get { let i = UserDefaults.standard.integer(forKey: "shortcut"); return choices.indices.contains(i) ? i : 0 }
        set { UserDefaults.standard.set(newValue, forKey: "shortcut") }
    }
    static var onPress: () -> Void = {}
    static var onSend: () -> Void = {}
    static let sendLabel = "⇧⌘Space"
    static var sends: Bool {
        get { UserDefaults.standard.object(forKey: "sends") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sends") }
    }
    private(set) static var failed = false
    private(set) static var sendFailed = false
    private static var refs: [EventHotKeyRef] = []
    private static var handler: EventHandlerRef?

    static func register() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let send = id.id == 2
                DispatchQueue.main.async { MainActor.assumeIsolated { send ? HotKey.onSend() : HotKey.onPress() } }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let k = choices[selected]
        failed = !add(1, k.code, k.modifiers)
        sendFailed = sends && !add(2, kVK_Space, shiftKey | cmdKey)
    }

    private static func add(_ id: UInt32, _ code: Int, _ modifiers: Int) -> Bool {
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(code), UInt32(modifiers), EventHotKeyID(signature: 0x484E_4752, id: id), GetApplicationEventTarget(), 0, &ref) == noErr, let ref else { return false }
        refs.append(ref)
        return true
    }
}
