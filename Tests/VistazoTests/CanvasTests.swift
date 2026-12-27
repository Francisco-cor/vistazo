import AppKit
import SwiftUI
import Testing
@testable import Vistazo

/// Drives the real editor with mouse and keyboard events.
@MainActor @Suite(.serialized, .enabled(if: NSScreen.main != nil)) struct CanvasTests {
    private let model: EditorModel
    private let panel: OverlayPanel
    private var canvas: CanvasView { panel.canvas }

    init() throws {
        let screen = try #require(NSScreen.main)
        let size = screen.frame.size
        let image = Self.wallpaper(Int(size.width), Int(size.height))
        model = EditorModel(capture: DisplayCapture(screen: screen, image: image, scale: 1, windows: [CGRect(x: 200, y: 100, width: 300, height: 200)]))
        model.style = InkStyle()
        panel = OverlayPanel(model: model, settings: Self.settings())
    }

    static func settings() -> AppSettings {
        let s = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        Provider.allCases.forEach { s[$0].hasKey = true }
        return s
    }

    static func wallpaper(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(srgbRed: 0.98, green: 0.75, blue: 0.45, alpha: 1), CGColor(srgbRed: 0.25, green: 0.35, blue: 0.65, alpha: 1)]
        ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: w, y: h), options: [])
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: Double(w) * 0.28, y: Double(h) * 0.3, width: Double(w) * 0.44, height: Double(h) * 0.42))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let lines = ["Invoice 2026-118", "Account   ES12 3456 7890 1234", "Subtotal         1,200.00", "Tax 21%            252.00", "Total            1,452.00"]
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: Double(w) * 0.32, y: Double(h) * 0.63 - Double(i) * 58), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 26, weight: i == 0 ? .bold : .regular), .foregroundColor: NSColor.black,
            ])
        }
        NSGraphicsContext.current = nil
        return ctx.makeImage()!
    }

    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: canvas.bounds.height - y), modifierFlags: [], timestamp: 0,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    private func drag(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
        canvas.mouseDown(with: event(.leftMouseDown, x0, y0))
        for i in 1...8 {
            let t = CGFloat(i) / 8
            canvas.mouseDragged(with: event(.leftMouseDragged, x0 + (x1 - x0) * t, y0 + (y1 - y0) * t))
        }
        canvas.mouseUp(with: event(.leftMouseUp, x1, y1))
    }
    private func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1) {
        canvas.mouseDown(with: event(.leftMouseDown, x, y, clicks: count))
        canvas.mouseUp(with: event(.leftMouseUp, x, y, clicks: count))
    }

    @Test func selectMoveAndResizeTheRegion() {
        drag(100, 100, 300, 250)
        #expect(model.region == CGRect(x: 100, y: 100, width: 200, height: 150))
        drag(200, 180, 250, 200)
        #expect(model.region == CGRect(x: 150, y: 120, width: 200, height: 150))
        drag(350, 270, 400, 300)
        #expect(model.region == CGRect(x: 150, y: 120, width: 250, height: 180))
        drag(200, 200, -900, -900)
        #expect(model.region?.origin == .zero)
    }

    @Test func aClickTakesTheWindow() {
        click(250, 150)
        #expect(model.region == CGRect(x: 200, y: 100, width: 300, height: 200))
    }

    @Test func aClickOnTheDesktopTakesTheScreen() {
        click(20, 600)
        #expect(model.region == model.bounds)
    }

    @Test func drawMoveDeleteAndUndo() {
        drag(100, 100, 500, 400)
        model.tool = .rectangle
        drag(150, 150, 250, 200)
        #expect(model.document.annotations.map(\.frame) == [CGRect(x: 150, y: 150, width: 100, height: 50)])
        click(300, 300)
        #expect(model.document.annotations.count == 1)
        model.tool = .move
        drag(150, 175, 170, 185)
        #expect(model.document.annotations[0].frame.origin == CGPoint(x: 170, y: 160))
        model.style.width = 6; model.style.width = 9
        #expect(model.document.annotations[0].style.width == 9)
        #expect(canvas.command("z", shift: false))
        #expect(model.document.annotations[0].style.width == 4)
        #expect(canvas.command("z", shift: false))
        #expect(model.document.annotations[0].frame.origin == CGPoint(x: 150, y: 150))
        click(150, 175)
        model.deleteSelected()
        #expect(model.document.annotations.isEmpty)
    }

    @Test func typeText() throws {
        drag(100, 100, 500, 400)
        model.tool = .text
        click(200, 200)
        let field = try #require(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        field.insertText("Hello", replacementRange: NSRange(location: 0, length: 0))
        click(300, 300)
        #expect(model.document.annotations.map(\.text) == ["Hello"])
        canvas.commitText()
        #expect(model.document.annotations.count == 1)
    }

    @Test func escapeClosesOneThingAtATime() {
        var cancelled = false
        model.perform = { if case .cancel = $0 { cancelled = true } }
        drag(100, 100, 500, 400)
        model.isAsking = true
        canvas.escape()
        #expect(!model.isAsking && !cancelled)
        canvas.escape()
        #expect(cancelled)
    }

    @Test func doubleClickAccepts() {
        var accepted = false
        model.perform = { if case .accept = $0 { accepted = true } }
        drag(100, 100, 500, 400)
        click(300, 300, count: 2)
        #expect(accepted)
    }

    @Test func readsText() async throws {
        let text = try await TextRecognition.read(Self.wallpaper(1600, 900))
        #expect(text.contains("Invoice 2026-118") && text.contains("Total"))
    }

    // MARK: Pictures for the README: VISTAZO_SNAPSHOTS=folder swift test --filter snapshots

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func snapshots() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        NSApplication.shared.setActivationPolicy(.accessory)
        let w = model.bounds.width, h = model.bounds.height
        panel.orderFrontRegardless()
        panel.makeKey()
        try await shoot(panel, folder, "0-start")

        drag(w * 0.28, h * 0.28, w * 0.72, h * 0.70)
        try await shoot(panel, folder, "1-region")
        model.tool = .pixelate
        drag(w * 0.40, h * 0.395, w * 0.60, h * 0.435)
        model.style.width = 5
        model.tool = .arrow
        drag(w * 0.64, h * 0.44, w * 0.565, h * 0.545)
        model.tool = .highlighter
        model.style.color = InkColor.palette[2]
        drag(w * 0.32, h * 0.52, w * 0.53, h * 0.52)
        model.style.color = InkColor.palette[0]
        model.tool = .number
        click(w * 0.305, h * 0.52)
        click(w * 0.305, h * 0.573)
        model.tool = .ellipse
        drag(w * 0.45, h * 0.545, w * 0.545, h * 0.60)
        try await shoot(panel, folder, "2-annotated")
        model.tool = .region
        model.question = "Is the tax right?"
        model.isAsking = true
        try await shoot(panel, folder, "3-ask")
        let capture = try #require(model.render().flatMap { ImageFile.png($0) })
        panel.orderOut(nil)

        let settings = Self.settings()
        let store = HistoryStore(folder: FileManager.default.temporaryDirectory.appending(path: "VistazoShots-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.folder) }
        let answer = "Yes. **21%** of 1,200.00 is 252.00, and the total adds up:\n\n- Subtotal: `1,200.00`\n- Tax: `252.00`\n\n```\n1200.00 * 1.21 = 1452.00\n```"
        let c = Conversation(messages: [ChatMessage(role: .user, text: "Is the tax right?"),
                                        ChatMessage(role: .assistant, text: answer, model: Provider.anthropic.suggestedModels[0])])
        try store.save(c, capture: capture)
        let old = Date.now.addingTimeInterval(-86400)
        try store.save(Conversation(created: old, updated: old, messages: [
            ChatMessage(role: .user, text: "Translate this message"), ChatMessage(role: .assistant, text: "…", model: Provider.google.suggestedModels[2]),
        ]), capture: capture)
        let pool = SessionPool(settings: settings, history: store)
        try await shoot(ChatView(session: pool.session(for: c), settings: settings) {}.frame(width: 440, height: 560), folder, "4-chat")
        try await shoot(HistoryView(history: store, settings: settings, pool: pool) {}.frame(width: 900, height: 560), folder, "5-history")
        try await shoot(GeneralSettings(settings: settings) { _ in }.frame(width: 580, height: 500), folder, "6-general")
        try await shoot(ProvidersSettings(settings: settings).frame(width: 580, height: 500), folder, "7-providers")
        settings[.chatgpt].hasKey = false
        try await shoot(ProvidersSettings(settings: settings, provider: .chatgpt).frame(width: 580, height: 500), folder, "9-chatgpt")
        try await shoot(ProvidersSettings(settings: settings, provider: .opencodeGo).frame(width: 580, height: 500), folder, "9-opencode")
        let local = LocalModels(settings: settings, offered: LocalModel.catalog, folder: URL.temporaryDirectory.appending(path: "none"))
        try await shoot(Form { LocalSection(settings: settings, local: local) }.formStyle(.grouped).frame(width: 580, height: 300), folder, "9-local")
        try await shoot(HistorySettings(settings: settings, history: store) {}.frame(width: 580, height: 500), folder, "8-history-settings")
    }

    /// The whole window, not only its pages: it once was narrower than them.
    @Test func settingsWindowFitsItsPages() async throws {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!)
        let store = HistoryStore(folder: URL.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)"))
        let window = SettingsWindow.make(settings: settings, history: store, onRecording: { _ in }, openHistory: {})
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let tabs = try #require(window.contentViewController as? NSTabViewController)
        for i in [0, 1, 2, 0] {
            tabs.selectedTabViewItemIndex = i
            try await Task.sleep(for: .milliseconds(500))
            let page = try #require(tabs.tabViewItems[i].viewController?.view)
            let frame = page.convert(page.bounds, to: nil)
            #expect(frame.width >= SettingsWindow.size.width && frame.height >= SettingsWindow.size.height, "tab \(i): \(frame)")
            #expect(window.contentLayoutRect.insetBy(dx: -1, dy: -1).contains(frame), "tab \(i): \(frame) in \(window.contentLayoutRect)")
            if let folder = ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] {
                try await shoot(window, URL(filePath: folder), "w-\(i)")
            }
        }
    }

    private func shoot(_ view: some View, _ folder: URL, _ name: String) async throws {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Vistazo"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        window.orderFrontRegardless()
        try await shoot(window, folder, name)
        window.orderOut(nil)
    }

    private func shoot(_ window: NSWindow, _ folder: URL, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(900))
        // A process may read its own windows without the screen recording permission. The call is
        // no longer in the SDK, so look it up by name.
        typealias Shot = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let image = unsafeBitCast(symbol, to: Shot.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)
        let png = try #require(image.flatMap { ImageFile.png($0.takeRetainedValue(), scale: 2) })
        try png.write(to: folder.appending(path: name + ".png"))
    }
}
