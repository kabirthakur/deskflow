import AppKit
import Carbon.HIToolbox

/// Global hotkeys via Carbon, which needs no Accessibility permission and fires on
/// keystrokes Deskflow synthesises. Both Macs register both keys, so whichever one
/// the cursor is on picks up the press and drives the switch from there.
final class Hotkeys {
    struct Binding {
        let keyCode: UInt32
        let modifiers: UInt32
        let action: () -> Void
    }

    static let controlOptionCommand = UInt32(controlKey | optionKey | cmdKey)
    static let keyOne = UInt32(kVK_ANSI_1)
    static let keyTwo = UInt32(kVK_ANSI_2)

    private static var bindings: [UInt32: Binding] = [:]
    private static var handler: EventHandlerRef?
    private var registered: [EventHotKeyRef?] = []
    private var nextID: UInt32 = 1

    func install(_ bindings: [Binding]) {
        installDispatcher()
        for binding in bindings {
            let id = nextID
            nextID += 1
            Self.bindings[id] = binding
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: OSType(0x4442_5247), id: id) // 'DBRG'
            let status = RegisterEventHotKey(
                binding.keyCode, binding.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref
            )
            if status == noErr {
                registered.append(ref)
            } else {
                log("could not register hotkey \(id) (OSStatus \(status)); another app may own it")
            }
        }
    }

    private func installDispatcher() {
        guard Self.handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id
                )
                guard status == noErr, let binding = Hotkeys.bindings[id.id] else { return OSStatus(eventNotHandledErr) }
                binding.action()
                return noErr
            },
            1, &spec, nil, &Self.handler
        )
    }
}
