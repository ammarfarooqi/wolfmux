import Carbon
import Foundation

struct CaptureShortcut {
    enum Modifiers: Int, CaseIterable {
        case commandShift, commandOption, controlOption, controlCommand

        var label: String {
            switch self {
            case .commandShift: "⇧⌘"
            case .commandOption: "⌥⌘"
            case .controlOption: "⌃⌥"
            case .controlCommand: "⌃⌘"
            }
        }

        var mask: UInt32 {
            switch self {
            case .commandShift: UInt32(cmdKey | shiftKey)
            case .commandOption: UInt32(cmdKey | optionKey)
            case .controlOption: UInt32(controlKey | optionKey)
            case .controlCommand: UInt32(controlKey | cmdKey)
            }
        }
    }

    static let keys: [(label: String, code: Int)] = [
        ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D),
        ("E", kVK_ANSI_E), ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H),
        ("I", kVK_ANSI_I), ("J", kVK_ANSI_J), ("K", kVK_ANSI_K), ("L", kVK_ANSI_L),
        ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O), ("P", kVK_ANSI_P),
        ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
        ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X),
        ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z),
    ]

    static let defaultKey = kVK_ANSI_C
    static let defaultModifiers = Modifiers.controlCommand
}

final class CaptureHotKey {
    private static let identifier = EventHotKeyID(signature: 0x574D4350, id: 1)
    private var eventHandler: EventHandlerRef?
    private var registeredKey: EventHotKeyRef?
    private let pressed: () -> Void

    init(pressed: @escaping () -> Void) {
        self.pressed = pressed
    }

    func register(key: Int, modifiers: CaptureShortcut.Modifiers) -> Bool {
        unregister()
        if eventHandler == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
            )
            let status = InstallEventHandler(
                GetApplicationEventTarget(), Self.handleEvent, 1, &eventType,
                Unmanaged.passUnretained(self).toOpaque(), &eventHandler
            )
            guard status == noErr else { return false }
        }
        return RegisterEventHotKey(
            UInt32(key), modifiers.mask, Self.identifier, GetApplicationEventTarget(), 0, &registeredKey
        ) == noErr
    }

    func unregister() {
        if let registeredKey { UnregisterEventHotKey(registeredKey) }
        registeredKey = nil
    }

    private static let handleEvent: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &identifier
        )
        guard status == noErr, identifier.signature == CaptureHotKey.identifier.signature,
              identifier.id == CaptureHotKey.identifier.id else { return OSStatus(eventNotHandledErr) }
        Unmanaged<CaptureHotKey>.fromOpaque(context).takeUnretainedValue().pressed()
        return noErr
    }

    deinit {
        unregister()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
