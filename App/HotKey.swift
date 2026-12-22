import AppKit
import Carbon.HIToolbox

/// A system-wide shortcut: works in every app, without extra permissions.
final class HotKey {
    /// A key together with ⌃⌥⌘.
    struct Key {
        let code: Int
        let id: UInt32
        let display: String

        /// Automatic movement on or off.
        static let idle = Key(code: kVK_ANSI_I, id: 1, display: "⌃⌥⌘I")
        /// The extra screen dim on or off: also the way back when the screen is too dark to see.
        static let dim = Key(code: kVK_ANSI_D, id: 2, display: "⌃⌥⌘D")
    }

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let id: UInt32
    private let action: () -> Void

    /// nil when the shortcut could not be registered (another app may own it).
    init?(_ key: Key, action: @escaping () -> Void) {
        self.id = key.id
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData = userData else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            // Every handler sees every shortcut of the app: pass on the ones that are not ours.
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard status == noErr, pressed.id == hotKey.id else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &type, me, &handler)
        guard installed == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: OSType(0x484D_4F55), id: key.id)  // "HMOU"
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let registered = RegisterEventHotKey(UInt32(key.code), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard registered == noErr else {
            if let handler = handler { RemoveEventHandler(handler) }
            handler = nil
            return nil
        }
    }

    deinit {
        if let ref = ref { UnregisterEventHotKey(ref) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}
