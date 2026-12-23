import AppKit
import Carbon
import CCSCore

final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?
    private(set) var pressTime: TimeInterval = 0
    private var gate = KeyPressGate()
    private let id: UInt32
    init(id: UInt32 = 1) {
        self.id = id
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == 0x43435332, identifier.id == hotkey.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) { hotkey.gate.release() }
            else if hotkey.gate.press() {
                // AppKit may still be presenting the first press when the second arrives.
                hotkey.pressTime = GetEventTime(event)
                hotkey.onPress?()
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func register(code: UInt32, modifiers: UInt32) throws {
        unregister()
        let status = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: 0x43435332, id: id), GetApplicationEventTarget(), 0, &reference)
        if status != noErr { throw NSError(domain: "CCS", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "This shortcut is unavailable. Choose another in Settings, or disable the old CCS Hammerspoon shortcut."]) }
    }
    func unregister() {
        gate.release()
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
    }
    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }
}
