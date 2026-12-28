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
    private lazy var statusMenu = StatusMenu(history: history, settings: settings) { [weak self] in self?.perform($0) }
    private var capture: CaptureSession?
    private var isStarting = false
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var chats: [NSWindow] = []
    /// The conversation started from the menu, until something is asked in it.
    private weak var blank: ChatSession?
    private var titles: Set<AnyCancellable> = []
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

    // MARK: Capture

    private func perform(_ command: StatusMenu.Command) {
        switch command {
        case .capture: start()
        case .captureAndAsk: start(asking: true)
        case .newConversation: converse()
        case .captureScreen: start(wholeScreen: true)
        case .captureLater:
            Task {
                try? await Task.sleep(for: .seconds(3))
                start()
            }
        case .open(let c): resume(c)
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

    private func start(wholeScreen: Bool = false, asking: Bool = false, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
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
                edit(displays, wholeScreen: wholeScreen, asking: asking, attachTo: session, onEnd: onEnd)
            } catch { onEnd(); alert(error) }
        }
    }

    private func edit(_ displays: [DisplayCapture], wholeScreen: Bool, asking: Bool = false, attachTo session: ChatSession? = nil, onEnd: @escaping () -> Void = {}) {
        capture = CaptureSession(captures: displays, wholeScreen: wholeScreen, asking: asking, settings: settings,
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
        let window = chatWindow(session, title: question)

        // Beside the captured area if there is room, otherwise wherever it fits.
        let area = (NSScreen.screens.first { $0.frame.intersects(region) } ?? .main)?.visibleFrame ?? region
        var frame = window.frame
        frame.origin.x = region.maxX + 16 + frame.width <= area.maxX ? region.maxX + 16 : region.minX - 16 - frame.width
        frame.origin.y = region.maxY - frame.height
        window.setFrame(Geometry.confine(frame, to: area.insetBy(dx: 10, dy: 10)), display: true)
        window.makeKeyAndOrderFront(nil)
        session.send(question)
    }

    /// Opens a conversation of the history to go on with it.
    private func resume(_ c: Conversation) {
        if let open = openChat(c.id) { return open.makeKeyAndOrderFront(nil) }
        showBelowMenu(chatWindow(pool.session(for: c), title: c.title))
    }

    /// A conversation without a capture. Pictures can be added to it, as to any other.
    private func converse() {
        if let blank, blank.conversation.messages.isEmpty, let open = openChat(blank.conversation.id) { return open.makeKeyAndOrderFront(nil) }
        let session = pool.new(capture: nil)
        blank = session
        let window = chatWindow(session, title: String(localized: "New Conversation"))
        session.$conversation.map(\.title).first { !$0.isEmpty }.sink { [weak window] in window?.title = $0 }.store(in: &titles)
        showBelowMenu(window)
    }

    private func openChat(_ id: UUID) -> NSWindow? { chats.first { $0.identifier?.rawValue == id.uuidString } }

    /// Below the menu it was chosen from.
    private func showBelowMenu(_ window: NSWindow) {
        if let area = NSScreen.underPointer?.visibleFrame {
            var frame = window.frame
            frame.origin = CGPoint(x: NSEvent.mouseLocation.x - frame.width / 2, y: area.maxY - frame.height)
            window.setFrame(Geometry.confine(frame, to: area.insetBy(dx: 10, dy: 10)), display: true)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func chatWindow(_ session: ChatSession, title: String) -> NSWindow {
        let window = EditablePanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 560),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        window.title = title
        window.identifier = NSUserInterfaceItemIdentifier(session.conversation.id.uuidString)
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
        chats.append(window)
        return window
    }

    private func openHistory() {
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
