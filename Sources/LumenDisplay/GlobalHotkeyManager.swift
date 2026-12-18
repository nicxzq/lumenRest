import Carbon

/// Register and release on the main thread. Requires no Accessibility access.
public final class GlobalHotkeyManager {
    private static let signature: OSType = 0x4C_75_52_65 // LuRe
    private var handler: EventHandlerRef?
    private var hotkey: EventHotKeyRef?
    private var onReset: (() -> Void)?

    public init() {}
    deinit { unregister() }

    @discardableResult
    public func register(onReset: @escaping () -> Void) -> OSStatus {
        unregister()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, event, context in
            guard let event = event, let context = context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID(signature: 0, id: 0)
            let result = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard result == noErr, id.signature == GlobalHotkeyManager.signature, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<GlobalHotkeyManager>.fromOpaque(context).takeUnretainedValue().onReset?()
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return status }

        let registration = RegisterEventHotKey(
            UInt32(kVK_ANSI_R), UInt32(cmdKey | controlKey | optionKey),
            EventHotKeyID(signature: Self.signature, id: 1), target, 0, &hotkey
        )
        if registration == noErr {
            self.onReset = onReset
        } else {
            unregister()
        }
        return registration
    }

    public func unregister() {
        if let hotkey = hotkey { UnregisterEventHotKey(hotkey) }
        if let handler = handler { RemoveEventHandler(handler) }
        hotkey = nil
        handler = nil
        onReset = nil
    }
}
