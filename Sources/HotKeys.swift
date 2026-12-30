import AppKit
import Carbon

/// System-wide shortcuts. All of them are Option + Shift + a number key.
final class HotKeys {
    private var actions: [UInt32: () -> Void] = [:]
    private var references: [EventHotKeyRef] = []

    init() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            Unmanaged<HotKeys>.fromOpaque(context!).takeUnretainedValue().actions[id.id]?()
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// Returns false when another app already owns the shortcut.
    @discardableResult
    func add(keyCode: Int, action: @escaping () -> Void) -> Bool {
        let id = UInt32(keyCode)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(id, UInt32(optionKey | shiftKey), EventHotKeyID(signature: 0x534E4150, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references.append(reference)
        actions[id] = action
        return true
    }
}
