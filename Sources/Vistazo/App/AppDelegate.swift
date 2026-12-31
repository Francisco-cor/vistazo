import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private lazy var history = HistoryStore(loadImmediately: false)
    private lazy var pool = SessionPool(settings: settings, history: history)
    private let hotKey = HotKey()
    private var statusItem: NSStatusItem?
    private lazy var statusMenu = StatusMenu(history: history, settings: settings, chats: chats) { [weak self] in self?.perform($0) }
    private var capture: CaptureSession?
    private var isStarting = false
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    /// Outlives the window, with what was written in a new conversation and not sent.
    private let historyPick = HistoryPick()
    private var historyClosing: NSObjectProtocol?
    private lazy var chats: ChatWindows = {
        let c = ChatWindows(settings: settings, pool: pool)
        c.takeCapture = { [weak self] in self?.addCapture(to: $0, from: $1) }
        c.openSettings = { [weak self] in self?.openSettings(tab: 1) }
        return c
    }()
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
        TextRecognition.prepare()

        // `--demo picture.png` opens the editor over a picture; it needs no permission.
        if let i = CommandLine.arguments.firstIndex(of: "--demo"), CommandLine.arguments.count > i + 1 {
            return demo(URL(filePath: CommandLine.arguments[i + 1]))
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "Vistazo")
        item.menu = statusMenu.menu
        statusItem = item

        hotKey.action = { [weak self] command in
            guard let self else { return }
            switch command {
            case .capture: start()
            case .conversation: chats.newConversation()
            }
        }
        watcher = settings.$shortcut.sink { [weak self] shortcut in
            guard let self else { return }
            register(shortcut)
        }

        Output.removeOldTemporaries()
        LocalModels.shared.removeUnfinished()
        Task {
            await history.load()
            history.prune(days: settings.historyDays, keeping: pool.openIDs)
        }
        pruneTimer = .scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { Output.removeOldTemporaries(); self.map { $0.history.prune(days: $0.settings.historyDays, keeping: $0.pool.openIDs) } }
        }
        pruneTimer?.tolerance = 3600

        if !ScreenCapture.isAllowed || SystemShortcuts.owns(settings.shortcut) { openSettings() }
    }

    /// Opening the app again from Finder or Spotlight shows the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openSettings() }
        return false
    }

    private func register(_ shortcut: Shortcut) {
        (settings.captureShortcutActive, settings.conversationShortcutActive) = hotKey.register(shortcut)
    }

    // MARK: Capture

    private func perform(_ command: StatusMenu.Command) {
        switch command {
        case .capture: start()
        case .captureAndAsk: start(asking: true)
        case .newConversation: chats.converse()
        case .lastRegion: start(reuseRegion: true)
        case .captureScreen: start(wholeScreen: true)
        case .captureLater:
            let delay = settings.captureDelay
            Task {
                try? await Task.sleep(for: .seconds(delay))
                start()
            }
        case .open(let c): chats.resume(c)
        case .history: openHistory()
        case .settings: openSettings()
        }
    }

    /// Another capture for an open conversation. Its window hides so that it does not cover the screen.
    private func addCapture(to session: ChatSession, from window: NSWindow?) {
        guard capture == nil, !isStarting else { return }
        window?.orderOut(nil)
        start(attachTo: session) { [weak window] in window?.makeKeyAndOrderFront(nil) }
    }

    private func start(wholeScreen: Bool = false, reuseRegion: Bool = false, asking: Bool = false, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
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
                edit(displays, wholeScreen: wholeScreen, reuseRegion: reuseRegion, asking: asking, attachTo: session, onEnd: onEnd)
            } catch { onEnd(); alert(error) }
        }
    }

    private func edit(_ displays: [DisplayCapture], wholeScreen: Bool, reuseRegion: Bool = false, asking: Bool = false, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
        capture = CaptureSession(captures: displays, wholeScreen: wholeScreen, reuseRegion: reuseRegion, asking: asking, settings: settings,
                                 onAsk: { [weak self] in self?.ask($0, scale: $1, question: $2, near: $3, privately: $4) },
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

    private func ask(_ image: CGImage, scale: CGFloat, question: String, near region: CGRect, privately: Bool) {
        Task {
            guard let png = await Task.detached(priority: .userInitiated, operation: { ImageFile.png(image, scale: scale) }).value else { return alert(AIError.badImage) }
            chats.ask(question, capture: png, near: region, privately: privately)
        }
    }

    private func openHistory() {
        if historyWindow == nil {
            let view = HistoryView(history: history, settings: settings, pool: pool,
                                   takeCapture: { [weak self] in self?.addCapture(to: $0, from: self?.historyWindow) },
                                   openSettings: { [weak self] in self?.openSettings(tab: 1) }, pick: historyPick)
            let window = view.window
            window.center()
            window.setFrameAutosaveName("History")
            historyWindow = window
            historyClosing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.historyClosed() }
            }
        }
        show(historyWindow)
    }

    /// A closed window does not draw again, and would keep the private conversation that it had.
    private func historyClosed() {
        history.vault.lock()
        historyClosing.map(NotificationCenter.default.removeObserver)
        historyClosing = nil
        let window = historyWindow
        historyWindow = nil
        // Another one can have the name, to open in the same place.
        window?.setFrameAutosaveName("")
        DispatchQueue.main.async { window?.contentViewController = nil }
    }

    private func openSettings(tab: Int? = nil) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindow.make(settings: settings, history: history, onRecording: { [weak self] recording in
                guard let self else { return }
                if recording { hotKey.unregister() } else { register(settings.shortcut) }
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

    private func alert(_ error: Error) {
        NSApp.activate()
        NSAlert(error: error).runModal()
    }

    // MARK: Menus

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
class EditablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.performTextEditing(in: self) || super.performKeyEquivalent(with: event)
    }
}
