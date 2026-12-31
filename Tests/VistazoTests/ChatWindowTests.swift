import AppKit
import Carbon
import SwiftUI
import Testing
@testable import Vistazo

@MainActor @Suite(.serialized) struct ChatWindowTests {
    private let settings = CanvasTests.settings()
    private let store = HistoryStore(folder: URL.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)"))

    private func key(_ c: String, _ window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!
    }

    @Test func privateWindowHidesPreviewAndTitle() throws {
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        chats.newConversation()
        let window = try #require(chats.windows.first)
        defer { window.close() }
        window.session.setPrivate(true)
        let open = OpenWindows()
        open.show(chats.windows)
        #expect(open.cards.count == 1 && open.cards.first?.picture == nil)
        #expect(window.title == String(localized: "Private Conversation"))
    }

    @Test func globalShortcutsDispatchSeparately() throws {
        #expect(Shortcut.standard.label == "⇧⌘2")
        #expect(Shortcut.conversation.label == "⇧⌘1")
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        defer { chats.windows.forEach { $0.close() } }
        let keys = HotKey()
        var captures = 0
        keys.action = { command in
            switch command {
            case .capture: captures += 1
            case .conversation: chats.newConversation()
            }
        }

        // Send Carbon events to this test process only. Never claim the user's global shortcuts.
        func press(_ command: HotKey.Command) throws {
            var event: EventRef?
            let result = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                     GetCurrentEventTime(), 0, &event)
            try #require(result == noErr)
            let keyEvent = try #require(event)
            defer { ReleaseEvent(keyEvent) }
            var key = EventHotKeyID(signature: 0x5653_545A, id: command.rawValue)
            let set = SetEventParameter(keyEvent, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        MemoryLayout<EventHotKeyID>.size, &key)
            try #require(set == noErr)
            let sent = SendEventToEventTarget(keyEvent, GetApplicationEventTarget())
            #expect(sent == noErr)
        }
        try withExtendedLifetime(keys) {
            try press(.conversation)
            try press(.conversation)
            try press(.capture)
        }
        #expect(captures == 1)
        #expect(chats.windows.count == 2 && chats.windows.allSatisfy { $0.session.isBlank })
        #expect(Set(chats.windows.map { $0.session.conversation.id }).count == 2)
        #expect(store.conversations.isEmpty)
    }

    @Test func clearingStartsAgainAndKeepsTheConversation() async throws {
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        defer { chats.windows.forEach { $0.close() } }
        let old = Conversation(messages: [ChatMessage(role: .user, text: "Old question"), ChatMessage(role: .assistant, text: "Answer")], withoutCapture: true)
        try store.save(old)
        chats.resume(old)
        let window = try #require(chats.windows.first)
        #expect(window.title == "Old question" && !window.session.isBlank)
        window.setFrame(CGRect(x: 200, y: 200, width: 500, height: 600), display: true)
        let frame = window.frame
        #expect(window.performKeyEquivalent(with: key("k", window)))
        for _ in 0..<150 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(chats.windows.count == 1 && window.session.isBlank && window.title != "Old question" && window.frame == frame)
        #expect(window.firstResponder is NSTextView)
        #expect(store.conversations.map(\.id) == [old.id] && store.conversations[0].messages.count == 2)

        // It is not in any window now, so it opens in another.
        chats.resume(old)
        #expect(chats.windows.count == 2)
        // The menu brings the empty one; the button always opens another.
        chats.converse()
        #expect(chats.windows.count == 2)
        #expect(window.performKeyEquivalent(with: key("n", window)))
        #expect(chats.windows.count == 3 && chats.windows[2].session !== window.session && chats.windows[2].session.isBlank)
        chats.windows[2].close()
        #expect(chats.windows.count == 2)
    }

    @Test func tablesKeepTheirFormat() throws {
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let answer = "# Title\n\n| Quality | **Top** | A\\|B |\n|---|---:|:-:|\n| GA & <b | 2,010 |  |\n| `x` | [web](https://a.com/?a=1&b=2) | 1 |\n\n1. One\n   - Two\n2. [x] Three"
        guard case .table(let table)? = Markdown.parse(answer).first(where: { if case .table = $0 { true } else { false } }) else { Issue.record("no table"); return }
        Markdown.copy(table, to: board)
        #expect(board.string(forType: .tabularText) == "Quality\tTop\tA|B\nGA & <b\t2,010\t\nx\tweb\t1")
        let source = try #require(board.string(forType: .string))
        guard case .table(let again)? = Markdown.parse(source).first else { Issue.record("not a table: \(source)"); return }
        #expect(again.columns == table.columns && Markdown.tabs(again) == Markdown.tabs(table))
        let html = try #require(board.string(forType: .html))
        #expect(html.contains("GA &amp; &lt;b</td>") && html.contains("text-align:right") && html.contains("href=\"https://a.com/?a=1&amp;b=2\"") && html.contains("border:1px solid"))

        // What an app that reads RTF, such as TextEdit, gets: real cells.
        func cells(_ type: NSPasteboard.PasteboardType) throws -> Int {
            let data = try #require(board.data(forType: type))
            let text = try #require(type == .rtf ? NSAttributedString(rtf: data, documentAttributes: nil) : NSAttributedString(html: data, documentAttributes: nil))
            var found: Set<ObjectIdentifier> = []
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { v, _, _ in
                (v as? NSParagraphStyle)?.textBlocks.filter { $0 is NSTextTableBlock }.forEach { found.insert(ObjectIdentifier($0)) }
            }
            return found.count
        }
        #expect(try cells(.rtf) == 9 && cells(.html) == 9)

        Markdown.copy(answer, to: board)
        #expect(board.string(forType: .string) == answer)
        let whole = try #require(board.string(forType: .html))
        #expect(whole.contains("<h1>Title</h1>") && whole.contains("<ol><li>One<ul><li>Two</li></ul></li><li>☑ Three</li></ol>"))
        #expect(try cells(.rtf) == 9)
    }

    private func fill(_ count: Int) throws {
        for i in 1...count {
            let date = Date.now.addingTimeInterval(Double(i) * 60 - 7200)
            try store.save(Conversation(created: date, updated: date, messages: [ChatMessage(role: .user, text: "Question \(i) about something that is written in the capture"),
                                                                                ChatMessage(role: .assistant, text: "# Answer \(i)\n\nIt is a **door**, and it is open.\n\n| A | B |\n|---|---|\n| 1 | 2 |", model: settings.currentModel)],
                                        withoutCapture: i % 3 == 0 ? true : nil),
                           capture: i % 3 == 0 ? nil : ImageFile.png(CanvasTests.wallpaper(400, 300)))
        }
    }

    @Test func theMenuSaysTheDelayOfTheCapture() throws {
        defer { try? FileManager.default.removeItem(at: store.folder) }
        let defaults = try #require(UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)"))
        let settings = AppSettings(defaults: defaults)
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        let status = StatusMenu(history: store, settings: settings, chats: chats) { _ in }
        func title() -> String? {
            status.menuNeedsUpdate(status.menu)
            return status.menu.items.first { if case .captureLater? = $0.representedObject as? StatusMenu.Command { true } else { false } }?.title
        }
        #expect(title()?.contains("3") == true)
        settings.captureDelay = 10
        #expect(title()?.contains("10") == true && AppSettings(defaults: defaults).captureDelay == 10)
        // One that is not offered.
        settings.captureDelay = 0
        #expect(AppSettings(defaults: defaults).captureDelay == 3)
    }

    @Test func theMenuManagesTheOpenWindows() async throws {
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        defer { chats.windows.forEach { $0.close() }; try? FileManager.default.removeItem(at: store.folder) }
        var chosen: [StatusMenu.Command] = []
        let status = StatusMenu(history: store, settings: settings, chats: chats) { chosen.append($0) }
        func hosts() -> [MenuHost] { status.menu.items.compactMap { $0.view as? MenuHost } }
        #expect(hosts().isEmpty)
        guard case .capture? = status.menu.items[0].representedObject as? StatusMenu.Command, case .captureAndAsk? = status.menu.items[1].representedObject as? StatusMenu.Command,
              case .newConversation? = status.menu.items[2].representedObject as? StatusMenu.Command else { Issue.record("The captures and the new conversation are not the first ones"); return }

        try fill(14)
        status.menuNeedsUpdate(status.menu)
        // Only the conversations, and no more than fit.
        #expect(hosts().map(\.frame.height) == [RecentView.row * 9.5])
        status.close { chosen.append(.history) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(chosen.count == 1)

        for c in store.conversations.prefix(3) { chats.resume(c) }
        try await Task.sleep(for: .milliseconds(300))
        status.menuNeedsUpdate(status.menu)
        #expect(hosts().last?.frame.height == RecentView.row * 5.5)
        #expect(hosts().count == 2 && status.open.cards.map(\.window.title) == chats.windows.reversed().map(\.title))
        #expect(status.open.cards.allSatisfy { $0.picture != nil })

        for card in status.open.cards {
            let rep = try #require(card.picture?.representations.first)
            #expect(rep.pixelsWide <= 201 && rep.pixelsHigh <= 181)
        }
        status.menuDidClose(status.menu)
        #expect(status.open.cards.isEmpty && chats.windows.count == 3)
        status.menuNeedsUpdate(status.menu)
        let items = status.menu.items.count
        status.open.close([chats.windows[0]])
        #expect(chats.windows.count == 2 && status.open.cards.count == 2 && store.conversations.count == 14)
        chats.windows[0].session.draft = "Not sent"
        #expect(chats.windows[0].session.hasUnsent && !chats.windows[1].session.hasUnsent)
        // With the last one the section goes away, also from the open menu.
        status.open.close(chats.windows)
        #expect(chats.windows.isEmpty && hosts().map(\.frame.height) == [RecentView.row * 9.5] && status.menu.items.count == items - 2)
    }

    private func historyWindow(_ pick: HistoryPick, _ pool: SessionPool) -> NSWindow {
        let window = HistoryView(history: store, settings: settings, pool: pool, openSettings: {}, pick: pick).window
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        return window
    }

    @Test func theHistoryStartsConversations() async throws {
        defer { try? FileManager.default.removeItem(at: store.folder) }
        try fill(3)
        let pool = SessionPool(settings: settings, history: store), pick = HistoryPick()
        let window = historyWindow(pick, pool)
        defer { window.close() }
        pick.selection = [store.conversations[0].id]
        #expect(!pick.isNew)
        pick.start(pool)
        let fresh = try #require(pick.fresh)
        #expect(pick.isNew && pick.selection.isEmpty && fresh.isBlank)
        for _ in 0..<150 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.firstResponder is NSTextView)
        // Looking at another one does not lose what was written.
        fresh.draft = "Not sent"
        pick.selection = [store.conversations[1].id]
        pick.start(pool)
        #expect(pick.fresh === fresh)
        // Once asked, it is one more of the list, and the plus gives another.
        try store.save(Conversation(id: fresh.conversation.id, messages: [ChatMessage(role: .user, text: "Asked")], withoutCapture: true))
        for _ in 0..<150 where pick.isNew { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!pick.isNew && pick.selection == [fresh.conversation.id])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func historySnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = nil; try? FileManager.default.removeItem(at: store.folder) }
        try fill(6)
        let pool = SessionPool(settings: settings, history: store), pick = HistoryPick()
        let window = historyWindow(pick, pool)
        defer { window.close() }
        pick.start(pool)
        try await Task.sleep(for: .seconds(1))
        try CanvasTests.picture(of: window.windowNumber, folder.appending(path: "h-new.png"))
    }

    /// The menu as it opens, with real clicks in it. VISTAZO_SNAPSHOTS=folder swift test --filter statusMenuSnapshot
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func statusMenuSnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        NSApplication.shared.appearance = ProcessInfo.processInfo.environment["VISTAZO_LOOK"].flatMap { NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua) }
        defer { NSApp.appearance = nil }
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        defer { chats.windows.forEach { $0.close() }; try? FileManager.default.removeItem(at: store.folder) }
        try fill(12)
        for c in store.conversations.prefix(4) { chats.resume(c) }
        chats.converse()
        try await Task.sleep(for: .milliseconds(800))
        let status = StatusMenu(history: store, settings: settings, chats: chats) { _ in }
        let clock = ContinuousClock()
        print("menu built in", clock.measure { status.menuNeedsUpdate(status.menu) })
        func own() -> Set<Int> {
            Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }.compactMap { $0[kCGWindowNumber as String] as? Int })
        }
        /// The list goes from front to back.
        func front() -> Int? {
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? Int }.first { n in chats.windows.contains { $0.windowNumber == n } }
        }
        var picked: ChatWindow?
        let before = own()
        let timer = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated {
                RunLoop.current.run(mode: .eventTracking, before: .now + 0.3)
                for (i, w) in own().subtracting(before).enumerated() { try? CanvasTests.picture(of: w, folder.appending(path: "s-\(i).png")) }
                @MainActor func spin(_ time: TimeInterval) { let end = Date.now + time; while Date.now < end { RunLoop.current.run(mode: .eventTracking, before: end) } }
                // Points from the top left corner.
                @MainActor func mouse(_ types: [NSEvent.EventType], _ host: Int, _ x: CGFloat, _ y: CGFloat) {
                    guard let view = status.menu.items.compactMap({ $0.view as? MenuHost })[host] as MenuHost?, let window = view.window else { return print("no window") }
                    let point = view.convert(CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
                    for type in types {
                        if type == .mouseMoved {
                            // The system sends these when the pointer goes in.
                            @MainActor func enter(_ v: NSView) {
                                for area in v.trackingAreas {
                                    guard let owner = area.owner as? NSResponder, let e = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { continue }
                                    owner.mouseEntered(with: e)
                                    if let m = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: e.timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { owner.mouseMoved(with: m) }
                                }
                                v.subviews.forEach(enter)
                            }
                            enter(view)
                        } else if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
                    }
                    spin(0.25)
                }
                @MainActor func shoot(_ name: String) { for w in own().subtracting(before) { try? CanvasTests.picture(of: w, folder.appending(path: name)) } }
                mouse([.mouseMoved], 1, 100, 60)
                shoot("s-row.png")
                mouse([.mouseMoved], 0, 103, 36)
                shoot("s-card.png")
                mouse([.leftMouseDown, .leftMouseUp], 0, 104, 37)
                print("menu: after the x,", chats.windows.count, "windows,", status.open.cards.count, "cards, menu open:", own().subtracting(before).count)
                shoot("s-closed.png")
                if ProcessInfo.processInfo.environment["VISTAZO_LOOK"] == "light" {
                    status.open.close(chats.windows)
                    spin(0.4)
                    shoot("s-none.png")
                    return status.menu.cancelTracking()
                }
                picked = status.open.cards[1].window
                #expect(front() != picked?.windowNumber)
                mouse([.leftMouseDown, .leftMouseUp], 0, 170, 70)
                status.menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        chats.windows[0].makeKeyAndOrderFront(nil)
        // From a timer, as from a click: inside a task, no other would run until the menu closes.
        var isClosed = false
        RunLoop.main.add(Timer(timeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated { status.menu.popUp(positioning: nil, at: CGPoint(x: 300, y: 850), in: nil); isClosed = true }
        }, forMode: .common)
        for _ in 0..<100 where !isClosed { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(chats.windows.isEmpty || chats.windows.count == 4 && picked != nil && front() == picked?.windowNumber)
    }

    @Test func compactModelPickerFitsAndLoadsModelsInNarrowChat() async throws {
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        chats.newConversation()
        let window = try #require(chats.windows.first)
        defer { window.close() }
        window.setContentSize(CGSize(width: 340, height: 400))
        try await Task.sleep(for: .milliseconds(250))
        func picker(_ view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton, button.isTransparent { return button }
            return view.subviews.lazy.compactMap(picker).first
        }
        let content = try #require(window.contentView)
        let button = try #require(picker(content))
        let bounds = button.convert(button.bounds, to: content)
        #expect(bounds.width > 60 && bounds.height >= 20 && content.bounds.contains(bounds))
        let menu = try #require(button.menu)
        // Populate the native menu without entering AppKit's modal tracking loop.
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.count > 1)
    }

    /// VISTAZO_SNAPSHOTS=folder swift test --filter windowSnapshot
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func windowSnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        let chats = ChatWindows(settings: settings, pool: SessionPool(settings: settings, history: store))
        defer { chats.windows.forEach { $0.close() } }
        let c = Conversation(messages: [ChatMessage(role: .user, text: "¿Puedes sacar la tabla de la imagen con todas sus columnas?"), ChatMessage(role: .assistant, text: "| Calidad | Top | High |\n|---|---|---|\n| GA | 1 | 1 |\n| B | 7 | 3 |", model: settings.currentModel)], withoutCapture: true)
        try store.save(c)
        chats.resume(c)
        try await Task.sleep(for: .milliseconds(900))
        try CanvasTests.picture(of: chats.windows[0].windowNumber, folder.appending(path: "c-table.png"))
        chats.windows[0].session.setPrivate(true)
        chats.windows[0].session.draft = "¿Puedes explicarlo?"
        settings.webSearch = true
        chats.windows[0].setContentSize(CGSize(width: 340, height: 400))
        try await Task.sleep(for: .milliseconds(300))
        try CanvasTests.picture(of: chats.windows[0].windowNumber, folder.appending(path: "c-private.png"))
        chats.windows[0].session.setPrivate(false)
        chats.windows[0].session.draft = ""
        chats.windows[0].setContentSize(CGSize(width: 700, height: 400))
        try await Task.sleep(for: .milliseconds(300))
        try CanvasTests.picture(of: chats.windows[0].windowNumber, folder.appending(path: "c-wide.png"))
        _ = chats.windows[0].performKeyEquivalent(with: key("k", chats.windows[0]))
        try await Task.sleep(for: .milliseconds(600))
        try CanvasTests.picture(of: chats.windows[0].windowNumber, folder.appending(path: "c-clear.png"))
    }
}
