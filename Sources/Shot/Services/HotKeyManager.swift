import Carbon.HIToolbox
import Foundation

/// Global hotkey manager backed by Carbon's `RegisterEventHotKey`.
/// Works globally across all apps without requiring Accessibility permission.
@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()

    private struct Registration {
        let ref: EventHotKeyRef
        let action: @MainActor () -> Void
    }

    private var registrations: [UInt32: Registration] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    private let signature: OSType = 0x53484F54 // 'SHOT'

    private init() {}

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) -> UInt32? {
        installHandlerIfNeeded()

        let id = nextID
        nextID += 1

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard status == noErr, let ref = hotKeyRef else {
            return nil
        }

        registrations[id] = Registration(ref: ref, action: action)
        return id
    }

    func unregister(_ id: UInt32?) {
        guard let id, let entry = registrations.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(entry.ref)
    }

    func unregisterAll() {
        for (_, entry) in registrations {
            UnregisterEventHotKey(entry.ref)
        }
        registrations.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let capturedID = hotKeyID.id
                Task { @MainActor in
                    HotKeyManager.shared.handleHotKey(id: capturedID)
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            nil
        )
    }

    private func handleHotKey(id: UInt32) {
        registrations[id]?.action()
    }
}
