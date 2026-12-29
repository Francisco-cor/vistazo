import AppKit
import SwiftUI

/// Puts SwiftUI in an item of a menu.
final class MenuHost: NSHostingView<AnyView> {
    static let width: CGFloat = 410
    private let pointer = MenuPointer()

    init(_ view: some View, height: CGFloat) {
        super.init(rootView: AnyView(view.coordinateSpace(.named(MenuPointer.space)).environmentObject(pointer)))
        sizingOptions = []
        safeAreaRegions = []
        frame = CGRect(x: 0, y: 0, width: Self.width, height: height)
        autoresizingMask = .width
    }
    required init(rootView: AnyView) { fatalError() }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The area follows the size of the view by itself.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !trackingAreas.contains(where: { $0.owner === follower }) else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: follower))
    }
    private lazy var follower = Follower(self)

    private final class Follower: NSResponder {
        private weak var host: MenuHost?
        init(_ host: MenuHost) { self.host = host; super.init() }
        required init?(coder: NSCoder) { fatalError() }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) {
            guard let host else { return }
            let p = host.convert(event.locationInWindow, from: nil)
            host.pointer.point = CGPoint(x: p.x, y: host.isFlipped ? p.y : host.bounds.height - p.y)
        }
        override func mouseExited(with event: NSEvent) { host?.pointer.point = nil }
    }
}

/// Where the pointer is in the item. The app is not active while its menu is open, and what is under the
/// pointer also changes when the list moves.
final class MenuPointer: ObservableObject {
    static let space = "menu"
    @Published var point: CGPoint?
}

private struct Hover: ViewModifier {
    @EnvironmentObject private var pointer: MenuPointer
    @Binding var isOver: Bool
    @State private var frame = CGRect.null

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MenuPointer.space)) } action: { frame = $0; update(pointer.point) }
            .onReceive(pointer.$point, perform: update)
    }
    private func update(_ point: CGPoint?) {
        let now = point.map(frame.contains) ?? false
        if now != isOver { isOver = now }
    }
}

// MARK: Open windows

/// The chat windows as they were when the menu opened.
@MainActor
final class OpenWindows: ObservableObject {
    struct Card: Identifiable {
        let window: ChatWindow
        let picture: NSImage?
        var id: ObjectIdentifier { ObjectIdentifier(window) }
    }
    @Published private(set) var cards: [Card] = []
    /// There are no more.
    var onEmpty: () -> Void = {}

    /// The newest first.
    func show(_ windows: [ChatWindow]) { cards = windows.reversed().map { Card(window: $0, picture: $0.session.savesHistory ? $0.miniature() : nil) } }

    func close(_ closing: [ChatWindow]) {
        closing.forEach { $0.close() }
        cards.removeAll { card in closing.contains { $0 === card.window } }
        if cards.isEmpty { onEmpty() }
    }
}

extension ChatWindow {
    /// What it shows, also when something covers it. Unlike a capture, it needs no permission.
    func miniature() -> NSImage? {
        guard let view = contentView, !view.bounds.isEmpty else { return nil }
        let size = view.bounds.size
        // Only the top of the window is visible in the 100 × 90 card.
        let scale = min(1, max(200 / size.width, 180 / size.height))
        let crop = NSSize(width: min(size.width, 200 / scale), height: min(size.height, 180 / scale))
        let rect = CGRect(x: (size.width - crop.width) / 2, y: view.isFlipped ? 0 : size.height - crop.height,
                          width: crop.width, height: crop.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(crop.width * scale)), pixelsHigh: Int(ceil(crop.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = crop
        view.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: crop)
        image.addRepresentation(rep)
        return image
    }
}

struct OpenWindowsView: View {
    @ObservedObject var open: OpenWindows
    /// Without history, closing them all at once would lose everything.
    let canCloseAll: Bool
    let choose: (ChatWindow) -> Void
    static let height: CGFloat = 138

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Open Windows").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                Text(verbatim: "\(open.cards.count)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
                Spacer()
                if canCloseAll, open.cards.count > 1 {
                    Button("Close All") { open.close(open.cards.map(\.window).filter { !$0.session.hasUnsent && $0.session.savesHistory }) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                        .help("Windows with unsent or private messages stay open.")
                }
            }
            .padding(.horizontal, 15)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(open.cards) { card in
                        CardView(card: card, session: card.window.session, choose: { choose(card.window) }, close: { open.close([card.window]) })
                    }
                }
                .padding(.horizontal, 15)
            }
        }
        .padding(.vertical, 5)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private struct CardView: View {
        let card: OpenWindows.Card
        @ObservedObject var session: ChatSession
        let choose: () -> Void
        let close: () -> Void
        @State private var isOver = false

        var body: some View {
            Button(action: choose) {
                VStack(spacing: 4) {
                    Color(nsColor: .windowBackgroundColor)
                        .overlay(alignment: .top) {
                            if session.savesHistory, let picture = card.picture {
                                Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
                            } else if !session.savesHistory {
                                Image(systemName: "eye.slash").foregroundStyle(.secondary).padding(.top, 34)
                            }
                        }
                        .frame(width: 100, height: 90, alignment: .top).clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isOver ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator), lineWidth: isOver ? 2 : 1))
                        .overlay(alignment: .bottomTrailing) {
                            if session.isAnswering { ProgressView().controlSize(.mini).padding(4).background(.regularMaterial, in: Circle()).padding(4) }
                        }
                    Text(verbatim: card.window.title.replacing("\n", with: " ")).font(.system(size: 11)).lineLimit(1).truncationMode(.tail).frame(width: 100)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: card.window.title))
            .overlay(alignment: .topTrailing) {
                Button("Close window", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 15))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7))
                    .padding(4).opacity(isOver ? 1 : 0)
            }
            .modifier(Hover(isOver: $isOver))
        }
    }
}

// MARK: Recent conversations

/// The latest conversations, a few at a time.
struct RecentView: View {
    let conversations: [Conversation]
    let cover: (Conversation) async -> CGImage?
    let thumbnails: Thumbnails
    let choose: (Conversation) -> Void

    static let row: CGFloat = 38
    /// The half row tells that there are more below.
    /// Without open windows, it takes their place.
    static func height(_ count: Int, withWindows: Bool) -> CGFloat {
        let most = withWindows ? 5 : 9
        return row * (count > most ? CGFloat(most) + 0.5 : CGFloat(count))
    }

    @MainActor final class Thumbnails { var images: [UUID: NSImage] = [:] }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(conversations) { c in Row(conversation: c, cover: cover, thumbnails: thumbnails) { choose(c) } }
            }
            .background(PlainScroller())
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// The menu already has a background, so the bar goes without its own.
    private struct PlainScroller: NSViewRepresentable {
        final class Knob: NSScroller {
            override class var isCompatibleWithOverlayScrollers: Bool { true }
            override func draw(_ dirtyRect: NSRect) { drawKnob() }
            override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
        }
        final class Finder: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let scroll = enclosingScrollView, !(scroll.verticalScroller is Knob) else { return }
                scroll.verticalScroller = Knob()
            }
        }
        func makeNSView(context: Context) -> Finder { Finder() }
        func updateNSView(_ v: Finder, context: Context) {}
    }

    private struct Row: View {
        let conversation: Conversation
        let cover: (Conversation) async -> CGImage?
        let thumbnails: Thumbnails
        let choose: () -> Void
        @State private var isOver = false
        @State private var image: NSImage?

        private var detail: String {
            [conversation.messages.last { $0.model != nil }?.model?.name, conversation.updated.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")
        }

        var body: some View {
            Button(action: choose) {
                HStack(spacing: 8) {
                    Color.primary.opacity(0.12)
                        .overlay {
                            if let image = image ?? thumbnails.images[conversation.id] { Image(nsImage: image).resizable().scaledToFill() }
                            else if conversation.withoutCapture == true { Image(systemName: "text.bubble").font(.system(size: 12)).foregroundStyle(.secondary) }
                        }
                        .frame(width: 34, height: 24).clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: conversation.title.split(whereSeparator: \.isNewline).joined(separator: " ")).font(.system(size: 13))
                        Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(isOver ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isOver ? AnyShapeStyle(Color(nsColor: .selectedMenuItemTextColor)) : AnyShapeStyle(.primary))
                .padding(.horizontal, 10).frame(height: RecentView.row)
                .background { if isOver { Selection().clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) } }
                .padding(.horizontal, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(Hover(isOver: $isOver))
            .task {
                guard thumbnails.images[conversation.id] == nil, let small = await cover(conversation), !Task.isCancelled else { return }
                let ready = NSImage(cgImage: small, size: .zero)
                thumbnails.images[conversation.id] = ready
                image = ready
            }
        }
    }

    /// The same highlight as the items of the system.
    private struct Selection: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let v = NSVisualEffectView()
            v.material = .selection
            v.isEmphasized = true
            v.state = .active
            return v
        }
        func updateNSView(_ v: NSVisualEffectView, context: Context) {}
    }
}
