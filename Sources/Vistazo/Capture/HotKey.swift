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

/// macOS uses ⌃⇧⌘4 for "Copy picture of selected area to the clipboard", and its own
/// shortcuts win over those of any app.
enum SystemShortcuts {
    private static let domain = "com.apple.symbolichotkeys" as CFString
    private static let table = "AppleSymbolicHotKeys" as CFString
    private static let copyAreaID = "31"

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

    /// Turns the macOS ⌃⇧⌘4 shortcut on or off, as System Settings › Keyboard does.
    static func setCopyArea(enabled: Bool) {
        var all = CFPreferencesCopyAppValue(table, domain) as? [String: Any] ?? [:]
        var entry = all[copyAreaID] as? [String: Any] ?? [
            // Character, key code and Cocoa modifier flags of ⌃⇧⌘4.
            "value": ["type": "standard", "parameters": [52, 21, 1_441_792]] as [String: Any],
        ]
        entry["enabled"] = enabled
        all[copyAreaID] = entry
        CFPreferencesSetAppValue(table, all as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)

        // Makes the running session read the change without logging out.
        let apply = URL(filePath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        if let p = try? Process.run(apply, arguments: ["-u"]) { p.waitUntilExit() }
    }

    static func openKeyboardSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
}
