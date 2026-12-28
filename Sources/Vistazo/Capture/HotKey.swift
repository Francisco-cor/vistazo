import AppKit
import Carbon

/// A system-wide shortcut. Needs no accessibility permission.
@MainActor
final class HotKey {
    var action: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            let me = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { me.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    @discardableResult
    func register(_ s: Shortcut) -> Bool {
        unregister()
        return RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: 0x5653_545A, id: 1),
                                   GetApplicationEventTarget(), 0, &ref) == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

/// The shortcuts of macOS win over those of any app.
enum SystemShortcuts {
    /// Whether an active macOS shortcut uses this combination.
    static func owns(_ s: Shortcut) -> Bool {
        var out: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&out) == noErr,
              let list = out?.takeRetainedValue() as? [[String: Any]] else { return false }
        return list.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true
                && ($0[kHISymbolicHotKeyCode] as? NSNumber)?.uint32Value == s.keyCode
                && ($0[kHISymbolicHotKeyModifiers] as? NSNumber)?.uint32Value == s.modifiers
        }
    }

    static func openKeyboardSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
}
