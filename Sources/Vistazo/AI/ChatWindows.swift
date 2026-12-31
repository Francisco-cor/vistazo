import AppKit
import Combine
import SwiftUI

/// The floating windows with conversations.
@MainActor
final class ChatWindows: NSObject, NSWindowDelegate {
    private(set) var windows: [ChatWindow] = []
    private let settings: AppSettings
    private let pool: SessionPool
    var takeCapture: (ChatSession, NSWindow?) -> Void = { _, _ in }
    var openSettings: () -> Void = {}

    init(settings: AppSettings, pool: SessionPool) {
        self.settings = settings
        self.pool = pool
    }

    /// About a capture, beside its area if there is room, and otherwise wherever it fits.
    func ask(_ question: String, capture png: Data, near region: CGRect, privately: Bool = false) {
        let session = pool.new(capture: png)
        session.setPrivate(privately)
        let window = make(session)
        let area = (NSScreen.screens.first { $0.frame.intersects(region) } ?? .main)?.visibleFrame ?? region
        var frame = window.frame
        frame.origin.x = region.maxX + 16 + frame.width <= area.maxX ? region.maxX + 16 : region.minX - 16 - frame.width
        frame.origin.y = region.maxY - frame.height
        show(window, frame, in: area)
        window.session.send(question)
    }

    /// Opens a conversation of the history to go on with it.
    func resume(_ c: Conversation) {
        if let open = windows.first(where: { $0.session.conversation.id == c.id }) { return open.makeKeyAndOrderFront(nil) }
        showBelowMenu(make(pool.session(for: c)))
    }

    /// A conversation without a capture. Pictures can be added to it, as to any other.
    func converse() {
        if let blank = windows.first(where: \.session.isBlank) { return blank.makeKeyAndOrderFront(nil) }
        newConversation()
    }

    /// The global shortcut always creates a window, even if another is empty.
    func newConversation() {
        if let last = windows.last, last.screen == NSScreen.underPointer { return open(from: last) }
        showBelowMenu(make(pool.new(capture: nil)))
    }

    /// Another window, a little below the one it was asked from.
    private func open(from other: NSWindow) {
        let window = make(pool.new(capture: nil))
        show(window, other.frame.offsetBy(dx: 28, dy: -28), in: (other.screen ?? .main)?.visibleFrame ?? other.frame)
    }

    /// Starts again in the same window. What there was stays in the history, and an answer that is arriving gets there too.
    private func clear(_ window: ChatWindow) {
        guard !window.session.isBlank else { return }
        if !window.session.isKept { window.session.stop() }
        if window.session.isPrivate { MarkdownView.forget() }
        fill(window, with: pool.new(capture: nil))
        window.makeKeyAndOrderFront(nil)
    }

    private func make(_ session: ChatSession) -> ChatWindow {
        let window = ChatWindow(session: session)
        window.onNew = { [weak self, weak window] in if let window { self?.open(from: window) } }
        window.onClear = { [weak self, weak window] in if let window { self?.clear(window) } }
        fill(window, with: session)
        window.setContentSize(CGSize(width: 440, height: 560))
        window.delegate = self
        windows.append(window)
        return window
    }

    private func fill(_ window: ChatWindow, with session: ChatSession) {
        window.show(session, AnyView(ChatView(
            session: session, settings: settings,
            takeCapture: { [weak self, weak window] in self?.takeCapture(session, window) },
            openSettings: { [weak self] in self?.openSettings() }).id(session.conversation.id)), settings: settings)
    }

    /// Below the menu it was chosen from.
    private func showBelowMenu(_ window: NSWindow) {
        guard let area = NSScreen.underPointer?.visibleFrame else { return window.makeKeyAndOrderFront(nil) }
        var frame = window.frame
        frame.origin = CGPoint(x: NSEvent.mouseLocation.x - frame.width / 2, y: area.maxY - frame.height)
        show(window, frame, in: area)
    }
    private func show(_ window: NSWindow, _ frame: CGRect, in area: CGRect) {
        window.setFrame(Geometry.confine(frame, to: area.insetBy(dx: 10, dy: 10)), display: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? ChatWindow else { return }
        // Nobody will see this answer, and it would go on using tokens or memory. A conversation that is in the
        // history may be open there too.
        if !window.session.isKept, !window.session.isSaved { window.session.stop() }
        if window.session.isPrivate { MarkdownView.forget() }
        windows.removeAll { $0 === window }
    }
}

final class ChatWindow: EditablePanel {
    private(set) var session: ChatSession
    var onNew: () -> Void = {}, onClear: () -> Void = {}
    private let content = NSHostingController(rootView: AnyView(EmptyView()))
    private let buttons = NSHostingView(rootView: AnyView(EmptyView()))
    private var naming: AnyCancellable?

    init(session: ChatSession) {
        self.session = session
        super.init(contentRect: CGRect(x: 0, y: 0, width: 440, height: 560),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        minSize = CGSize(width: 340, height: 320)
        contentViewController = content
        let bar = NSTitlebarAccessoryViewController()
        bar.layoutAttribute = .trailing
        buttons.frame = CGRect(x: 0, y: 0, width: 76, height: 28)
        buttons.sizingOptions = []
        buttons.safeAreaRegions = []
        bar.view = buttons
        addTitlebarAccessoryViewController(bar)
        // The system writes a long title under the buttons.
        if let zoom = standardWindowButton(.zoomButton), let titlebar = zoom.superview {
            titleVisibility = .hidden
            name.font = .titleBarFont(ofSize: 0)
            name.textColor = .secondaryLabelColor
            name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            name.translatesAutoresizingMaskIntoConstraints = false
            titlebar.addSubview(name)
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: zoom.trailingAnchor, constant: 14),
                name.trailingAnchor.constraint(lessThanOrEqualTo: titlebar.trailingAnchor, constant: -84),
                name.centerYAnchor.constraint(equalTo: zoom.centerYAnchor),
            ])
        }
    }
    override var title: String { didSet { name.stringValue = title.replacing("\n", with: " ") } }

    /// Lets the window be dragged from it.
    private final class Name: NSTextField { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    private let name = Name(labelWithString: "")

    func show(_ session: ChatSession, _ view: AnyView, settings: AppSettings) {
        self.session = session
        content.rootView = view
        buttons.rootView = AnyView(ChatButtons(session: session, settings: settings, onNew: { [weak self] in self?.onNew() }, onClear: { [weak self] in self?.onClear() }))
        // The first question names it.
        naming = session.$conversation.map(\.title).combineLatest(session.$isPrivate, settings.$keepHistory)
            .map { title, hidden, keep in
                if hidden || !keep { return String(localized: "Private Conversation") }
                return title.isEmpty ? String(localized: "New Conversation") : title
            }
            .removeDuplicates().sink { [weak self] in self?.title = $0 }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "n": onNew(); return true
            case "k": onClear(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct ChatButtons: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var settings: AppSettings
    var onNew: () -> Void
    var onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button("Clear", systemImage: "eraser", action: onClear)
                .help(session.isKept ? "Start a new conversation in this window (⌘K). This one stays in the history."
                                           : "Start a new conversation in this window (⌘K). Unsaved messages will be lost.")
                .disabled(session.isBlank)
            Button("New window", systemImage: "plus", action: onNew).help("Open another window with a new conversation (⌘N)")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).font(.system(size: 14, weight: .medium))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
