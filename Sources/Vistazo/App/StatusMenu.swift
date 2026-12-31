import AppKit
import SwiftUI

/// The menu of the menu bar icon: capture, ask, the open windows, and the latest conversations to go on with.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    enum Command { case capture, captureAndAsk, newConversation, lastRegion, captureScreen, captureLater, open(Conversation), history, settings }
    static let recentCount = 50

    let menu = NSMenu()
    private let history: HistoryStore
    private let settings: AppSettings
    private let perform: (Command) -> Void
    private let thumbnails = RecentView.Thumbnails()
    private let chats: ChatWindows
    let open = OpenWindows()
    private weak var recents: NSMenuItem?

    init(history: HistoryStore, settings: AppSettings, chats: ChatWindows, perform: @escaping (Command) -> Void) {
        self.history = history
        self.settings = settings
        self.chats = chats
        self.perform = perform
        super.init()
        menu.delegate = self
        menuNeedsUpdate(menu)
    }

    /// Built every time it opens, so the conversations and the shortcut are always the current ones.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(String(localized: "Take Capture") + "   " + settings.shortcut.label, "rectangle.dashed", .capture)
        add(String(localized: "Capture and Ask AI"), "sparkles", .captureAndAsk)
        add(String(localized: "New Conversation") + (settings.conversationShortcutActive ? "   " + Shortcut.conversation.label : ""), "square.and.pencil", .newConversation)

        let recent = Array(history.conversations.prefix(Self.recentCount))
        let ids = Set(recent.map(\.id))
        thumbnails.images = thumbnails.images.filter { ids.contains($0.key) }
        open.show(chats.windows)
        if !open.cards.isEmpty {
            let line = NSMenuItem.separator()
            menu.addItem(line)
            let windows = item(OpenWindowsView(open: open, canCloseAll: settings.keepHistory) { [weak self] window in
                self?.close { window.makeKeyAndOrderFront(nil) }
            }, height: OpenWindowsView.height)
            menu.addItem(windows)
            open.onEmpty = { [weak self] in
                [line, windows].forEach { self?.menu.removeItem($0) }
                // An open menu makes room for a new item, but not for one that grows.
                if let self, let old = recents, let i = menu.items.firstIndex(of: old) {
                    menu.removeItem(at: i)
                    menu.insertItem(item(recent, withWindows: false), at: i)
                }
            }
        }

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Recent Conversations")))
        if recent.isEmpty {
            menu.addItem(withTitle: history.isLoading ? String(localized: "Loading history…") : String(localized: "No questions yet"), action: nil, keyEquivalent: "")
        } else {
            let list = item(recent, withWindows: !open.cards.isEmpty)
            menu.addItem(list)
            recents = list
            add(String(localized: "All History…"), "clock", .history)
        }

        menu.addItem(.separator())
        if settings.lastRegion != nil {
            add(String(localized: "Capture Last Area"), "rectangle.dashed.badge.record", .lastRegion)
        }
        add(String(localized: "Capture Whole Screen"), "display", .captureScreen)
        add(String(localized: "Capture in \(settings.captureDelay) Seconds"), "timer", .captureLater)
        menu.addItem(.separator())
        add(String(localized: "Settings…"), "gearshape", .settings, key: ",")
        Self.show("power", in: menu.addItem(withTitle: String(localized: "Quit Vistazo"), action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    func menuDidClose(_ menu: NSMenu) {
        // Break the callback's reference to the menu item and release window snapshots.
        open.onEmpty = {}
        open.show([])
    }

    @discardableResult
    private func add(_ title: String, _ symbol: String, _ command: Command, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: #selector(choose), keyEquivalent: key)
        item.target = self
        item.representedObject = command
        Self.show(symbol, in: item)
        return item
    }

    private static func show(_ symbol: String, in item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        // macOS 27 hides the images of menus, but here they tell the conversations apart. Xcode 26
        // does not know the setting.
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        #endif
    }

    private func item(_ view: some View, height: CGFloat) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = MenuHost(view, height: height)
        return item
    }

    private func item(_ recent: [Conversation], withWindows: Bool) -> NSMenuItem {
        item(RecentView(conversations: recent, cover: { [history] in await history.thumbnail($0) }, thumbnails: thumbnails) { [weak self] c in
            self?.close { self?.perform(.open(c)) }
        }, height: RecentView.height(recent.count, withWindows: withWindows))
    }

    /// The menu closes first, so that it does not take the keyboard from the window.
    func close(then action: @escaping () -> Void) {
        menu.cancelTracking()
        DispatchQueue.main.async { action() }
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let command = item.representedObject as? Command { perform(command) }
    }
}
