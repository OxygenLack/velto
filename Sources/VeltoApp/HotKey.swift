import Carbon.HIToolbox

/// A system-wide shortcut through Carbon's hot keys: no Accessibility permission needed, unlike a
/// global event monitor. One instance per app.
@MainActor
final class HotKey {
    static let enabledKey = "globalShortcut"
    /// Shown in Settings and the menu.
    static let display = "⌃⌥V"

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) { self.action = action }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    func apply() { if Self.isEnabled { register() } else { unregister() } }

    private func register() {
        guard ref == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in hotKey.action() }
            return noErr
        }, 1, &spec, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x564C_544F), id: 1) // "VLTO"
        RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        ref = nil
        handler = nil
    }
}
