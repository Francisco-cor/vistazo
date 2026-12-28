import AppKit

/// The menu of the menu bar icon: capture, ask, and the latest conversations to go on with.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    enum Command { case capture, captureAndAsk, newConversation, captureScreen, captureLater, open(Conversation), history, settings }
    static let recentCount = 10

    let menu = NSMenu()
    private let history: HistoryStore
    private let settings: AppSettings
    private let perform: (Command) -> Void
    private var thumbnails: [UUID: NSImage] = [:]

    init(history: HistoryStore, settings: AppSettings, perform: @escaping (Command) -> Void) {
        self.history = history
        self.settings = settings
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
        add(String(localized: "New Conversation"), "square.and.pencil", .newConversation)

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Recent Conversations")))
        let recent = history.conversations.prefix(Self.recentCount)
        for c in recent { add(c) }
        if recent.isEmpty {
            menu.addItem(withTitle: String(localized: "No questions yet"), action: nil, keyEquivalent: "")
        } else {
            add(String(localized: "All History…"), "clock", .history)
        }

        menu.addItem(.separator())
        add(String(localized: "Capture Whole Screen"), "display", .captureScreen)
        add(String(localized: "Capture in 3 Seconds"), "timer", .captureLater)
        menu.addItem(.separator())
        add(String(localized: "Settings…"), "gearshape", .settings, key: ",")
        Self.show("power", in: menu.addItem(withTitle: String(localized: "Quit Vistazo"), action: #selector(NSApplication.terminate), keyEquivalent: "q"))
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

    private func add(_ c: Conversation) {
        let line = c.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        let item = add(line.count > 45 ? line.prefix(44) + "…" : line, "photo", .open(c))
        let when = c.updated.formatted(.relative(presentation: .named))
        item.subtitle = [c.messages.last { $0.model != nil }?.model?.name, when].compactMap { $0 }.joined(separator: " · ")
        if let ready = thumbnails[c.id] { return item.image = ready }
        guard let data = history.cover(c) else { return item.image = Self.bubble }
        // Decoding whole screens takes a while, so the menu opens first.
        Task { [weak self] in
            guard let small = await Task.detached(operation: { Self.thumbnail(data) }).value else { return }
            self?.thumbnails[c.id] = small
            item.image = small
        }
    }

    /// For the conversations without pictures.
    private static let bubble = NSImage(size: NSSize(width: 34, height: 24), flipped: false) { box in
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        let style = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor]))
        guard let symbol = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return true }
        symbol.draw(in: CGRect(x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
        return true
    }

    /// All the same size, so that the titles line up.
    private nonisolated static func thumbnail(_ data: Data) -> NSImage? {
        guard let image = ImageFile.load(data).flatMap({ ImageFile.resized($0, maxSide: 160) }) else { return nil }
        let size = NSSize(width: 34, height: 24)
        return NSImage(size: size, flipped: false) { box in
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).addClip()
            let f = max(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
            let w = CGFloat(image.width) * f, h = CGFloat(image.height) * f
            NSGraphicsContext.current?.cgContext.draw(image, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
            return true
        }
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let command = item.representedObject as? Command { perform(command) }
    }
}
