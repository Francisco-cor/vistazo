import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let settings = AppSettings.shared
    private lazy var history = HistoryStore()
    private lazy var pool = SessionPool(settings: settings, history: history)
    private let hotKey = HotKey()
    private var statusItem: NSStatusItem?
    private var capture: CaptureSession?
    private var isStarting = false
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var chats: [NSWindow] = []
    private var watcher: AnyCancellable?
    private var pruneTimer: Timer?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        // Notices models deleted by hand.
        LocalModels.shared.reload()

        // `--demo picture.png` opens the editor over a picture; it needs no permission.
        if let i = CommandLine.arguments.firstIndex(of: "--demo"), CommandLine.arguments.count > i + 1 {
            return demo(URL(filePath: CommandLine.arguments[i + 1]))
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "Vistazo")
        item.button?.target = self
        item.button?.action = #selector(iconClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = String(localized: "Click to capture, right-click for the menu")
        statusItem = item

        hotKey.action = { [weak self] in self?.start() }
        hotKey.register(settings.shortcut)
        watcher = settings.$shortcut.dropFirst().sink { [weak self] shortcut in
            self?.hotKey.register(shortcut)
        }

        history.prune(days: settings.historyDays)
        pruneTimer = .scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self.map { $0.history.prune(days: $0.settings.historyDays) } }
        }
        pruneTimer?.tolerance = 3600

        if !ScreenCapture.isAllowed || SystemShortcuts.owns(settings.shortcut) { openSettings() }
    }

    /// Opening the app again from Finder or Spotlight shows the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openSettings() }
        return false
    }

    @objc private func iconClicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.isDisjoint(with: [.control, .option]) == false
        if settings.iconCaptures, !wantsMenu { return start() }
        // With a menu set, the icon would always open it; so it has one only while it is open.
        statusItem?.menu = statusMenu()
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    // MARK: Capture

    @objc private func captureArea() { start() }
    @objc private func captureScreen() { start(wholeScreen: true) }
    @objc private func captureLater() {
        Task {
            try? await Task.sleep(for: .seconds(3))
            start()
        }
    }

    /// Another capture for an open conversation. Its window hides so that it does not cover the screen.
    private func addCapture(to session: ChatSession, from window: NSWindow?) {
        guard capture == nil, !isStarting else { return }
        window?.orderOut(nil)
        start(attachTo: session) { [weak window] in window?.makeKeyAndOrderFront(nil) }
    }

    private func start(wholeScreen: Bool = false, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
        // Pressing the shortcut again closes the editor.
        if let capture { return capture.close() }
        guard !isStarting else { return }
        guard ScreenCapture.isAllowed else {
            CGRequestScreenCaptureAccess()
            onEnd()
            return openSettings()
        }
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                // Lets the menu finish closing so that it is not in the picture.
                if session != nil || NSApp.currentEvent?.type == .leftMouseUp { try await Task.sleep(for: .milliseconds(200)) }
                let displays = try await ScreenCapture.allDisplays()
                guard !displays.isEmpty else { onEnd(); return NSSound.beep() }
                edit(displays, wholeScreen: wholeScreen, attachTo: session, onEnd: onEnd)
            } catch { onEnd(); alert(error) }
        }
    }

    private func edit(_ displays: [DisplayCapture], wholeScreen: Bool, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
        capture = CaptureSession(captures: displays, wholeScreen: wholeScreen, settings: settings,
                                 onAsk: { [weak self] in self?.ask($0, scale: $1, question: $2, near: $3) },
                                 onAttach: session.map { session in { session.attach($0, scale: $1) } },
                                 onSettings: { [weak self] in self?.openSettings(tab: 1) },
                                 onEnd: { [weak self] in self?.capture = nil; onEnd() })
    }

    private func demo(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let image = ImageFile.load(data), let screen = NSScreen.main else {
            print("Could not open \(url.path)")
            return NSApp.terminate(nil)
        }
        edit([DisplayCapture(screen: screen, image: image, scale: CGFloat(image.width) / screen.frame.width, windows: [])], wholeScreen: false)
    }

    // MARK: Windows

    private func ask(_ image: CGImage, scale: CGFloat, question: String, near region: CGRect) {
        guard let png = ImageFile.png(image, scale: scale) else { return alert(AIError.badImage) }
        let session = pool.new(capture: png)
        let window = EditablePanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 560),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        window.title = question
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.minSize = CGSize(width: 340, height: 320)
        window.contentViewController = NSHostingController(rootView: ChatView(
            session: session, settings: settings,
            takeCapture: { [weak self, weak window] in self?.addCapture(to: session, from: window) },
            openSettings: { [weak self] in self?.openSettings(tab: 1) }))
        window.setContentSize(CGSize(width: 440, height: 560))
        window.delegate = self

        // Beside the captured area if there is room, otherwise wherever it fits.
        let area = (NSScreen.screens.first { $0.frame.intersects(region) } ?? .main)?.visibleFrame ?? region
        var frame = window.frame
        frame.origin.x = region.maxX + 16 + frame.width <= area.maxX ? region.maxX + 16 : region.minX - 16 - frame.width
        frame.origin.y = region.maxY - frame.height
        window.setFrame(Geometry.confine(frame, to: area.insetBy(dx: 10, dy: 10)), display: true)
        chats.append(window)
        window.makeKeyAndOrderFront(nil)
        session.send(question)
    }

    @objc private func openHistory() {
        if historyWindow == nil {
            let view = HistoryView(history: history, settings: settings, pool: pool,
                                   takeCapture: { [weak self] in self?.addCapture(to: $0, from: self?.historyWindow) },
                                   openSettings: { [weak self] in self?.openSettings(tab: 1) })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = String(localized: "History")
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(CGSize(width: 900, height: 600))
            window.center()
            window.setFrameAutosaveName("History")
            historyWindow = window
        }
        show(historyWindow)
    }

    @objc private func openSettingsFromMenu() { openSettings() }

    private func openSettings(tab: Int? = nil) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindow.make(settings: settings, history: history, onRecording: { [weak self] recording in
                guard let self else { return }
                if recording { hotKey.unregister() } else { hotKey.register(settings.shortcut) }
            }, openHistory: { [weak self] in self?.openHistory() })
        }
        if let tab { (settingsWindow?.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = tab }
        show(settingsWindow)
    }

    private func show(_ window: NSWindow?) {
        window?.isReleasedWhenClosed = false
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { chats.removeAll { $0 === notification.object as? NSWindow } }

    private func alert(_ error: Error) {
        NSApp.activate()
        NSAlert(error: error).runModal()
    }

    // MARK: Menus

    private func statusMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ symbol: String, key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        add(String(localized: "Capture Area") + "   " + settings.shortcut.label, #selector(captureArea), "rectangle.dashed")
        add(String(localized: "Capture Whole Screen"), #selector(captureScreen), "display")
        add(String(localized: "Capture in 3 Seconds"), #selector(captureLater), "timer")
        menu.addItem(.separator())
        add(String(localized: "History…"), #selector(openHistory), "clock")
        add(String(localized: "Settings…"), #selector(openSettingsFromMenu), "gearshape", key: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit Vistazo"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return menu
    }

    /// Never visible, but ⌘C, ⌘V, ⌘W and ⌘Q in our windows come from here.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [(String, Selector, String)]) {
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        }
        submenu("Vistazo", [("Quit", #selector(NSApplication.terminate), "q")])
        submenu("Edit", [
            ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
            ("Cut", #selector(NSText.cut), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste), "v"), ("Select All", #selector(NSText.selectAll), "a"),
        ])
        submenu("Window", [("Close", #selector(NSWindow.performClose), "w")])
        return main
    }
}

/// The floating chat: takes the keyboard without bringing the whole app forward.
final class EditablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.performTextEditing(in: self) || super.performKeyEquivalent(with: event)
    }
}
