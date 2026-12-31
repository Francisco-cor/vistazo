import AppKit
import Carbon

/// A system-wide shortcut. Needs no accessibility permission.
@MainActor
final class HotKey {
    enum Command: UInt32 { case capture = 1, conversation }
    private static let signature: OSType = 0x5653_545A
    var action: (Command) -> Void = { _ in }
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var key = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == HotKey.signature, let command = Command(rawValue: key.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.action(command) }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        if let handler { RemoveEventHandler(handler) }
        for ref in refs { UnregisterEventHotKey(ref) }
    }

    /// A custom capture shortcut takes priority. Returns which ones macOS accepted. It also accepts one that another
    /// app has, and then both receive it, so nobody can tell from here.
    func register(_ capture: Shortcut) -> (capture: Bool, conversation: Bool) {
        unregister()
        guard handler != nil else { return (false, false) }
        let isCapture = install(capture, for: .capture)
        let chat = Shortcut.conversation
        guard capture.keyCode != chat.keyCode || capture.modifiers != chat.modifiers,
              !SystemShortcuts.owns(chat) else { return (isCapture, false) }
        return (isCapture, install(chat, for: .conversation))
    }

    private func install(_ shortcut: Shortcut, for command: Command) -> Bool {
        var ref: EventHotKeyRef?
        let key = EventHotKeyID(signature: Self.signature, id: command.rawValue)
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, key, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return false }
        refs.append(ref)
        return true
    }

    func unregister() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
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
