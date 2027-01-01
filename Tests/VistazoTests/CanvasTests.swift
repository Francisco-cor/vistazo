import AppKit
import Carbon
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

    static func note(_ text: String) -> CGImage {
        let ctx = CGContext(data: nil, width: 700, height: 260, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 700, height: 260))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 60, y: 95), withAttributes: [.font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.black])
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

    private func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            panel.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                             characters: code == 48 ? "\t" : "", charactersIgnoringModifiers: code == 48 ? "\t" : "", isARepeat: false, keyCode: code)!)
        }
    }

    @Test func theAreaCanBeChosenWithoutTheMouse() {
        panel.makeFirstResponder(canvas)
        press(48)
        #expect(model.region == CGRect(x: 200, y: 100, width: 300, height: 200))
        press(124, .shift)
        #expect(model.region == CGRect(x: 210, y: 100, width: 300, height: 200))
        press(124, [.option, .shift]); press(126, .option)
        #expect(model.region == CGRect(x: 210, y: 100, width: 310, height: 199))
        for _ in 0..<60 { press(123, [.option, .shift]) }
        #expect(model.region?.width == 10)
        model.region = nil
        press(125)
        #expect(model.region.map { canvas.bounds.contains($0) && $0.width > 100 } == true)
    }

    private func arrow(_ code: UInt16, down: Bool = true, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) {
        panel.sendEvent(NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                         characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat, keyCode: code)!)
    }

    /// It does not depend on how fast the keyboard repeats.
    @Test func aHeldArrowSpeedsUp() {
        panel.makeFirstResponder(canvas)
        model.region = CGRect(x: 0, y: 100, width: 100, height: 100)
        arrow(124)
        #expect(model.region?.minX == 1)
        // A short press is one point.
        canvas.moveHeld(for: 0.05); canvas.moveHeld(for: 0.05)
        arrow(124, isRepeat: true)
        #expect(model.region?.minX == 1 && !model.isDragging)
        for _ in 0..<60 { canvas.moveHeld(for: 1.0 / 60) }
        let early = model.region!.minX
        #expect(early > 200 && early < 900 && early == early.rounded() && model.isDragging)
        for _ in 0..<120 { canvas.moveHeld(for: 1.0 / 60) }
        #expect(model.region!.maxX == canvas.bounds.maxX)
        arrow(124, down: false)
        let end = model.region
        canvas.moveHeld(for: 0.05)
        #expect(model.region == end && !model.isDragging)

        // Two at once, resizing.
        model.region = CGRect(x: 0, y: 0, width: 100, height: 100)
        arrow(124, .option); arrow(125, .option)
        for _ in 0..<40 { canvas.moveHeld(for: 1.0 / 60) }
        #expect(model.region!.width > 200 && model.region!.width == model.region!.height && model.region!.origin == .zero)
        // The window loses the keyboard: nobody says that the keys went up.
        panel.resignKey()
        let left = model.region
        canvas.moveHeld(for: 0.05)
        #expect(model.region == left && !model.isDragging)

        // With ⌘ macOS never says that the arrow went up, so nothing may go on moving: it goes to the edge at once.
        let middle = CGRect(x: 300, y: 300, width: 100, height: 100)
        model.region = middle
        arrow(126, .command)
        arrow(126, .command, isRepeat: true)
        for _ in 0..<60 { canvas.moveHeld(for: 1.0 / 60) }
        #expect(model.region == CGRect(x: 300, y: 0, width: 100, height: 100) && !model.isDragging)
        arrow(125); arrow(125, down: false)
        #expect(model.region?.minY == 1)
        model.region = middle
        arrow(124, [.command, .option])
        #expect(model.region == CGRect(x: 300, y: 300, width: canvas.bounds.maxX - 300, height: 100))
        // ⌘ pressed while the arrow was already moving it.
        model.region = middle
        arrow(123)
        canvas.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                   characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
        arrow(123, .command, isRepeat: true)
        for _ in 0..<60 { canvas.moveHeld(for: 1.0 / 60) }
        #expect(model.region?.minX == 299)

        // A drawing: one step to undo, however long it was held.
        model.document.add(Annotation(tool: .rectangle, points: [.zero, CGPoint(x: 50, y: 50)], style: InkStyle()))
        model.tool = .move
        model.select(model.document.annotations[0].id)
        arrow(125)
        for _ in 0..<60 { canvas.moveHeld(for: 1.0 / 60) }
        arrow(125, down: false)
        #expect(model.document.annotations[0].frame.minY > 100)
        model.undo()
        #expect(model.document.annotations[0].frame.minY == 0)
    }

    /// Nothing of the frozen screen stays after Esc, nor in memory.
    @Test func cancellingRemovesTheFrozenScreenAtOnce() throws {
        let before = Set(NSApp.windows.filter { $0 is OverlayPanel && $0.isVisible }.map(\.windowNumber))
        func mine() -> [OverlayPanel] { NSApp.windows.compactMap { $0 as? OverlayPanel }.filter { $0.isVisible && !before.contains($0.windowNumber) } }
        weak var editor: EditorModel?
        var ended = false, time = Duration.zero
        try autoreleasepool {
            let session = CaptureSession(captures: [model.capture], wholeScreen: true, settings: Self.settings(), onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
            let overlay = try #require(mine().last)
            editor = overlay.canvas.model
            overlay.makeFirstResponder(overlay.canvas)
            time = ContinuousClock().measure { overlay.canvas.escape() }
            #expect(ended && mine().isEmpty)
            withExtendedLifetime(session) {}
        }
        for _ in 0..<20 where editor != nil { RunLoop.main.run(until: .now + 0.05) }
        print("CANCEL", time, "released:", editor == nil)
        #expect(editor == nil)
    }

    /// A translation must never show what the user covered, nor stay when the area changes.
    @Test func translationReplacesTheTextBelowTheDrawings() async throws {
        let area = CGRect(x: 100, y: 100, width: 400, height: 200)
        model.region = area
        let secret = Annotation(tool: .rectangle, points: [CGPoint(x: 100, y: 200), CGPoint(x: 500, y: 300)], style: InkStyle(color: InkColor(red: 0, green: 0, blue: 0), filled: true), isMask: true)
        model.document.add(secret)
        let original = try #require(model.render()), png = try #require(ImageFile.png(original))
        var seen: CGImage?
        let read: (CGImage) async throws -> [CaptureTranslation.Line] = { image in
            seen = image
            // The second one is where the black box is.
            return [.init(text: "The window cannot be closed now", frame: CGRect(x: 10, y: 10, width: 300, height: 24)),
                    .init(text: "Your password was changed", frame: CGRect(x: 10, y: 120, width: 300, height: 24))]
        }
        var languages: [String] = []
        let translate: ([String], Locale.Language, Locale.Language) -> AsyncThrowingStream<(Int, String), Error> = { texts, from, to in
            languages = [from.minimalIdentifier, to.minimalIdentifier]
            return AsyncThrowingStream { c in texts.indices.forEach { c.yield(($0, "Texto \($0)")) }; c.finish() }
        }
        model.toggleTranslation(to: "es", read: read, translate: translate)
        for _ in 0..<200 where model.translationState == .working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.translationState == .done && model.showsTranslation && languages == ["en", "es"])
        #expect(model.translation.first?.frame == CGRect(x: 110, y: 110, width: 300, height: 24))
        #expect(try ImageFile.png(#require(seen)) == png)
        let translated = try #require(model.render())
        #expect(ImageFile.png(translated) != png)
        // The covered half is the same, pixel by pixel.
        let half = CGRect(x: 0, y: 100, width: 400, height: 100)
        #expect(try ImageFile.png(#require(translated.cropping(to: half))) == ImageFile.png(#require(original.cropping(to: half))))
        model.toggleTranslation()
        let again = try #require(model.render())
        #expect(!model.showsTranslation && ImageFile.png(again) == png)
        model.region = area.offsetBy(dx: 5, dy: 0)
        #expect(model.translation.isEmpty && model.translationState == .idle)

        model.toggleTranslation(read: { _ in [] }, translate: translate)
        for _ in 0..<200 where model.translationState == .working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.translationState == .noText && !model.showsTranslation)
        model.toggleTranslation(read: read) { _, _, _ in AsyncThrowingStream { $0.finish(throwing: CaptureTranslation.Failure.needsLanguages) } }
        for _ in 0..<200 where model.translationState == .working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.translationState == .needsLanguages && model.translation.isEmpty)
    }

    /// Longer than the original, with neighbours and at the edges.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil)) func longTranslationSnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        let area = CGRect(x: 100, y: 100, width: 620, height: 330)
        let items: [(String, String, CGFloat, CGPoint)] = [
            ("Software update", "Actualización del software del sistema operativo", 28, CGPoint(x: 20, y: 14)),
            ("Off", "Desactivado", 18, CGPoint(x: 20, y: 64)), ("On", "Activado", 18, CGPoint(x: 70, y: 64)), ("1,452.00", "", 18, CGPoint(x: 150, y: 64)),
            ("Sign in again to go on.", "Vuelve a iniciar sesión con tu nombre de usuario y tu contraseña para poder continuar con lo que estabas haciendo.", 18, CGPoint(x: 20, y: 110)),
            ("This cannot be undone.", "Esta acción es permanente y no se puede deshacer.", 18, CGPoint(x: 20, y: 136)),
            ("Name", "Nombre completo del titular", 18, CGPoint(x: 20, y: 210)), ("Total", "Importe total con impuestos", 18, CGPoint(x: 90, y: 210)),
            ("Save", "Guardar los cambios", 18, CGPoint(x: 572, y: 210)),
            ("Contact support.", "Ponte en contacto con el servicio de asistencia técnica si el problema continúa.", 18, CGPoint(x: 20, y: 302)),
            ("Close", "Cerrar la ventana", 18, CGPoint(x: 566, y: 302)),
        ]
        let image = NSImage(size: canvas.bounds.size, flipped: true) { box in
            NSColor(white: 0.13, alpha: 1).setFill(); box.fill()
            NSColor.white.setFill(); area.fill()
            for (text, _, size, p) in items { (text as NSString).draw(at: CGPoint(x: area.minX + p.x, y: area.minY + p.y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]) }
            return true
        }.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let scale = CGFloat(image.width) / canvas.bounds.width
        let editor = EditorModel(capture: DisplayCapture(screen: model.capture.screen, image: image, scale: scale, windows: []))
        editor.region = area
        let read: (CGImage) async throws -> [CaptureTranslation.Line] = { _ in
            items.map { text, _, size, p in
                let s = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)])
                return .init(text: text, frame: CGRect(x: p.x * scale, y: p.y * scale, width: s.width * scale, height: s.height * scale))
            }
        }
        editor.toggleTranslation(to: "es", read: read) { texts, _, _ in
            AsyncThrowingStream { c in
                for (i, t) in texts.enumerated() { c.yield((i, items.first { $0.0 == t }?.1 ?? t)) }
                c.finish()
            }
        }
        for _ in 0..<200 where editor.translationState == .working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(editor.translation.count == items.count - 1)
        try ImageFile.png(#require(editor.render()))?.write(to: folder.appending(path: "translation-long.png"))
        let window = OverlayPanel(model: editor, settings: Self.settings())
        window.orderFrontRegardless()
        try await shoot(window, folder, "translation-screen")
        window.orderOut(nil)
    }

    /// Reads and translates for real, if this Mac has the languages. VISTAZO_TRANSLATE=1, and VISTAZO_SNAPSHOTS for the picture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_TRANSLATE"] != nil)) func realTranslation() async throws {
        let image = NSImage(size: canvas.bounds.size, flipped: true) { box in
            NSColor(white: 0.13, alpha: 1).setFill(); box.fill()
            NSColor.white.setFill(); CGRect(x: 100, y: 100, width: 620, height: 330).fill()
            let text = [("Software update", 28.0, 120.0), ("Your session has expired, please sign in again to continue", 18, 180), ("working on your documents.", 18, 204),
                        ("This action cannot be undone.", 18, 260), ("Total   1,452.00", 18, 300), ("Contact support if the problem continues.", 18, 340)]
            for (line, size, y) in text { (line as NSString).draw(at: CGPoint(x: 120, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]) }
            return true
        }.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let editor = EditorModel(capture: DisplayCapture(screen: model.capture.screen, image: image, scale: CGFloat(image.width) / canvas.bounds.width, windows: []))
        for round in 1...2 {
            editor.region = CGRect(x: 100, y: 100, width: 620, height: 330 + CGFloat(round))
            let start = Date.now
            var first: Double?
            editor.toggleTranslation(to: "es")
            while editor.translationState == .working, Date.now.timeIntervalSince(start) < 60 {
                try await Task.sleep(for: .milliseconds(5))
                if first == nil, !editor.translation.isEmpty { first = Date.now.timeIntervalSince(start) }
            }
            print("TRANSLATION", round, editor.translationState, "first", first ?? -1, "all", Date.now.timeIntervalSince(start), editor.translation.map(\.text))
        }
        #expect(editor.translationState == .done && editor.translation.count == 5)
        if let folder = ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] {
            try ImageFile.png(#require(editor.render()))?.write(to: URL(filePath: folder).appending(path: "translation.png"))
        }
    }

    /// Only one registration per app fits, so another one here makes it fail. Nobody has a key with all of these.
    @Test func aShortcutThatMacOSRejectsIsNoticed() {
        let shortcut = Shortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey), key: "F19")
        var taken: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x54455354, id: 1)
        #expect(RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &taken) == noErr)
        let hotKey = HotKey()
        #expect(!hotKey.register(shortcut).capture)
        taken.map { _ = UnregisterEventHotKey($0) }
        #expect(hotKey.register(shortcut).capture)
        hotKey.unregister()
    }

    /// What VoiceOver finds in a view.
    private func elements(_ view: some View) async throws -> [(label: String, help: String, isSelected: Bool)] {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        var out: [(String, String, Bool)] = []
        // Nobody makes them until something like VoiceOver asks.
        let asks = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: asks)
        defer { NSApp.accessibilitySetValue(false, forAttribute: asks) }
        try await Task.sleep(for: .milliseconds(300))
        func walk(_ item: Any, _ depth: Int) {
            let item = item as AnyObject
            func value(_ key: String) -> Any? { item.responds(to: Selector((key))) ? item.value(forKey: key) : nil }
            if let label = value("accessibilityLabel") as? String {
                out.append((label, value("accessibilityHelp") as? String ?? "", value("isAccessibilitySelected") as? Bool == true))
            }
            (value("accessibilityChildren") as? [Any])?.forEach { walk($0, depth + 1) }
        }
        if let view = window.contentView { walk(view, 0) }
        return out
    }

    private func type(_ letter: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                         characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)!)
    }

    @Test func everyToolHasItsKey() async throws {
        #expect(Set(Tool.allCases.map(\.key)).count == Tool.allCases.count)
        panel.makeFirstResponder(canvas)
        // There are no tools until there is an area.
        type("p", 35)
        #expect(model.tool == .region)
        model.region = CGRect(x: 100, y: 100, width: 400, height: 300)
        for tool in Tool.allCases.reversed() {
            type(String(tool.key))
            #expect(model.tool == tool)
        }
        type("P", 35, .shift)
        #expect(model.tool == .pen)
        for flags in [NSEvent.ModifierFlags.command, .control, .option] {
            type("a", 0, flags)
            #expect(model.tool == .pen)
        }
        // The key of the V, with a Russian and with a Greek keyboard.
        for letter in ["м", "ω"] {
            model.tool = .pen
            type(letter, 9)
            #expect(model.tool == .move)
        }
        let found = try await elements(ToolsBar(model: model))
        #expect(found.contains { $0.label == "Pen" && $0.help.hasSuffix("(P)") } && found.contains { $0.label == "Undo" && $0.help == "Undo" })
    }

    /// It reads the capture, and not what is drawn on it nor how dark it looks.
    @Test func theEyedropperCopiesTheColorOfTheCapture() async throws {
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally(); panel.orderOut(nil) }
        canvas.board = board
        panel.orderFrontRegardless()
        let w = canvas.bounds.width, h = canvas.bounds.height
        model.region = CGRect(x: w * 0.25, y: h * 0.25, width: w * 0.4, height: h * 0.4)
        model.document.add(Annotation(tool: .rectangle, points: [CGPoint(x: w * 0.6, y: h * 0.3), CGPoint(x: w * 0.64, y: h * 0.4)], style: InkStyle(filled: true)))
        let swatch = try #require(canvas.subviews.compactMap { $0 as? SwatchView }.first)
        panel.makeFirstResponder(canvas)
        type("i")
        #expect(model.tool == .eyedropper && model.styledTool == nil && swatch.isHidden)
        func move(_ x: CGFloat, _ y: CGFloat) { canvas.mouseMoved(with: event(.mouseMoved, x, y)) }
        move(w * 0.62, h * 0.35)
        #expect(!swatch.isHidden && swatch.text == "#FFFFFF")
        // Outside of the area it looks darker, but the color is the same.
        let dark = CGPoint(x: w * 0.1, y: h * 0.5), color = try #require(model.renderer.color(at: dark)?.hex)
        click(dark.x, dark.y)
        #expect(board.string(forType: .string) == color && swatch.text.hasPrefix(color + " ·"))
        #expect(model.document.annotations.count == 1 && model.region?.minX == w * 0.25)
        for p in [CGPoint(x: 1, y: 1), CGPoint(x: w - 1, y: 1), CGPoint(x: 1, y: h - 1), CGPoint(x: w - 1, y: h - 1)] {
            move(p.x, p.y)
            #expect(canvas.bounds.contains(swatch.frame) && !swatch.frame.contains(p))
        }
        if let folder = ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] {
            for (name, p) in [("eyedropper", CGPoint(x: w * 0.62, y: h * 0.35)), ("eyedropper-dark", dark)] {
                move(p.x, p.y)
                try await shoot(panel, URL(filePath: folder), name)
            }
        }
        model.tool = .pen
        canvas.refresh()
        #expect(swatch.isHidden)
    }

    @Test func lettersStillWriteTextAndQuestions() async throws {
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        model.region = CGRect(x: 100, y: 100, width: 400, height: 300)
        model.tool = .text
        click(200, 200)
        #expect(canvas.isEditingText)
        type("a")
        #expect(model.tool == .text && canvas.isEditingText)
        canvas.commitText()
        #expect(model.document.annotations.last?.text == "a")
        model.isAsking = true
        try await Task.sleep(for: .milliseconds(300))
        panel.makeFirstResponder(canvas)
        type("r")
        for _ in 0..<50 where model.question.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.tool == .text && model.question == "r")
    }

    @Test func theColorsHaveNames() async throws {
        model.tool = .pen
        model.style.color = InkColor.palette[4]
        let found = try await elements(ToolsBar(model: model))
        #expect(found.contains { $0.label == "Red" && !$0.isSelected } && found.contains { $0.label == "White" })
        #expect(found.contains { $0.label == "Blue" && $0.isSelected })
    }

    /// Extracting text while the translation is on show copies the translation.
    @Test func extractingATranslationCopiesIt() async throws {
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally(); Toast.hide() }
        let capture = CaptureSession(captures: [model.capture], wholeScreen: false, settings: Self.settings(), onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: {})
        capture.board = board
        let editor = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas.model)
        editor.region = CGRect(x: 100, y: 100, width: 300, height: 200)
        let line = CaptureTranslation.Line(text: "The window is open", frame: CGRect(x: 10, y: 10, width: 200, height: 24))
        editor.toggleTranslation(to: "es", read: { _ in [line] }) { _, _, _ in AsyncThrowingStream { $0.yield((0, "La ventana está abierta")); $0.finish() } }
        for _ in 0..<200 where editor.translationState == .working { try await Task.sleep(for: .milliseconds(10)) }
        editor.perform(.extractText)
        #expect(board.string(forType: .string) == "La ventana está abierta")
        if let folder = ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] {
            let notice = try #require(NSApp.windows.last { $0.isVisible && $0.level == .statusBar && $0 is NSPanel })
            try await shoot(notice, URL(filePath: folder), "translation-copied")
        }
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

    /// A Retina display and one at 1x on its right, 180 points higher, with a window over both.
    @Test func eachDisplayTakesItsPartAtItsOwnDensity() throws {
        let screen = model.capture.screen, size = screen.frame.size
        let shared = CGRect(x: size.width - 140, y: 100, width: 400, height: 300)
        let displays: [(origin: CGPoint, scale: CGFloat, part: CGRect)] = [
            (.zero, 2, CGRect(x: size.width - 140, y: 100, width: 140, height: 300)),
            (CGPoint(x: size.width, y: -180), 1, CGRect(x: 0, y: 280, width: 260, height: 300)),
        ]
        for (origin, scale, part) in displays {
            let windows = ScreenCapture.local([shared], to: CGRect(origin: origin, size: size))
            let image = Self.wallpaper(Int(size.width * scale), Int(size.height * scale))
            let editor = EditorModel(capture: DisplayCapture(screen: screen, image: image, scale: scale, windows: windows))
            let overlay = OverlayPanel(model: editor, settings: Self.settings())
            func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: 0,
                                   windowNumber: overlay.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            overlay.canvas.mouseDown(with: mouse(.leftMouseDown, part.midX, part.midY))
            overlay.canvas.mouseUp(with: mouse(.leftMouseUp, part.midX, part.midY))
            #expect(editor.region == part, "\(scale)x")
            let window = try #require(editor.renderer.export(part, annotations: []))
            #expect(window.width == Int(part.width * scale) && window.height == Int(part.height * scale), "\(scale)x")

            // Dragging over the edge, to the other display, stops there.
            editor.region = nil
            let inside = part.minX == 0 ? 100 : size.width - 100, outside = part.minX == 0 ? -300 : size.width + 300
            overlay.canvas.mouseDown(with: mouse(.leftMouseDown, inside, 200))
            overlay.canvas.mouseDragged(with: mouse(.leftMouseDragged, outside, 250))
            overlay.canvas.mouseUp(with: mouse(.leftMouseUp, outside, 250))
            let edge = CGRect(x: part.minX == 0 ? 0 : size.width - 100, y: 200, width: 100, height: 50)
            #expect(editor.region == edge, "\(scale)x")
            let strip = try #require(editor.renderer.export(edge, annotations: []))
            #expect(strip.width == Int(100 * scale) && strip.height == Int(50 * scale), "\(scale)x")
        }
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
        model.tool = .rectangle
        drag(150, 150, 250, 200)
        model.tool = .move
        click(150, 175)
        canvas.escape()
        #expect(model.selectedID == nil && !cancelled)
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

    @Test func aCaptureCanBeForAnOpenConversation() throws {
        var added: CGImage?, ended = false
        let capture = CaptureSession(captures: [model.capture], wholeScreen: true, settings: Self.settings(), onAsk: { _, _, _, _, _ in },
                                     onAttach: { image, _ in added = image }, onSettings: {}, onEnd: { ended = true })
        let overlay = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible })
        #expect(overlay.canvas.command("\r", shift: false))
        #expect(ended && added != nil)
        withExtendedLifetime(capture) {}
    }

    /// ⌘V reaches the conversation even while its text field has the keyboard.
    @Test func picturesCanBePasted() async throws {
        let board = NSPasteboard.general
        let before = (board.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        defer {
            board.clearContents()
            board.writeObjects(before.map { types in
                let item = NSPasteboardItem()
                types.forEach { item.setData($0.1, forType: $0.0) }
                return item
            })
        }
        let store = HistoryStore(folder: URL.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)"))
        let settings = Self.settings()
        let session = SessionPool(settings: settings, history: store).new(capture: try #require(ImageFile.png(Self.note("A"))))
        let window = EditablePanel(contentRect: CGRect(x: 0, y: 0, width: 440, height: 560), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: ChatView(session: session, settings: settings) {})
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))
        func paste() -> Bool {
            window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!)
        }
        func field(_ v: NSView) -> NSView? { v is NSTextField && (v as! NSTextField).isEditable || v is NSTextView && (v as! NSTextView).isEditable ? v : v.subviews.lazy.compactMap(field).first }
        window.makeFirstResponder(window.contentView.flatMap(field))
        #expect(window.firstResponder is NSTextView)
        board.clearContents()
        board.setData(ImageFile.png(Self.note("B"))!, forType: .png)
        #expect(paste())
        for _ in 0..<100 where session.pending.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.pending.count == 1)
        // The picture must not take the focus away from the question.
        #expect(window.firstResponder is NSTextView, "The focus is in \(String(describing: window.firstResponder)), key window: \(window.isKeyWindow)")
        board.clearContents()
        board.setString("words", forType: .string)
        #expect(paste(), "The focus is in \(String(describing: window.firstResponder)), with \(board.types ?? [])")
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.draft == "words" && session.pending.count == 1)
    }

    @Test func theQuestionBoxStaysAsItWasLeft() async throws {
        let defaults = UserDefaults(suiteName: "VistazoTests-\(UUID().uuidString)")!
        AppSettings(defaults: defaults)[.anthropic].hasKey = true
        var ended = false
        func capture() throws -> (CaptureSession, CanvasView, EditorModel) {
            let s = CaptureSession(captures: [model.capture], wholeScreen: true, settings: AppSettings(defaults: defaults),
                                   onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
            let canvas = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas)
            return (s, canvas, canvas.model)
        }
        func type(_ text: String, _ canvas: CanvasView) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: canvas.window!.windowNumber, context: nil,
                                     characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
            canvas.window?.firstResponder?.keyDown(with: e)
        }
        var (session, canvas, editor) = try capture()
        #expect(!editor.isAsking)
        editor.toggleAsking()
        try await Task.sleep(for: .milliseconds(400))
        #expect(canvas.window?.firstResponder is NSTextView)
        session.close()

        (session, canvas, editor) = try capture()
        try await Task.sleep(for: .milliseconds(400))
        // Open and with the cursor in it, but the shortcuts are still for the capture until the user writes.
        #expect(editor.isAsking && canvas.isAwaitingQuestion)
        "Why?".forEach { type(String($0), canvas) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.question == "Why?")
        ended = false
        canvas.escape()
        #expect(editor.isAsking && !ended && canvas.window?.firstResponder === canvas)
        canvas.escape()
        #expect(ended)

        (session, canvas, editor) = try capture()
        #expect(editor.isAsking)
        editor.toggleAsking()
        session.close()
        (session, canvas, editor) = try capture()
        #expect(!editor.isAsking)
        session.close()
    }

    @Test func aPictureIsEditedBeforeSendingIt() async throws {
        let picture = Self.wallpaper(1200, 800)
        var edited: CGImage?, closed = 0
        let editor = try #require(PictureViewer.editor(picture, in: CGSize(width: 440, height: 560), onEdit: { edited = $0 }, onClose: { closed += 1 }))
        let canvas = CanvasView(model: editor, settings: Self.settings(), isEmbedded: true)
        // Shown at half its size, as when the window is made smaller.
        canvas.frame.size = CGSize(width: editor.bounds.width / 2, height: editor.bounds.height / 2)
        canvas.setBoundsSize(editor.bounds.size)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(canvas)
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // Untouched, it stays as it was.
        editor.perform(.accept)
        #expect(edited == nil && closed == 1)

        editor.tool = .rectangle
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 50, y: 40)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 150, y: 90)))
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 150, y: 90)))
        let frame = try #require(editor.document.annotations.first?.frame)
        #expect(abs(frame.minX - 50) < 1 && abs(frame.width - 100) < 1 && abs(frame.height - 50) < 1)
        // Cutting the right half.
        editor.tool = .region
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: editor.bounds.maxX, y: editor.bounds.midY)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: editor.bounds.midX, y: editor.bounds.midY)))
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: editor.bounds.midX, y: editor.bounds.midY)))
        editor.perform(.accept)
        let result = try #require(edited)
        #expect(abs(result.width - 600) <= 3 && abs(result.height - 800) <= 2 && closed == 2)

        let store = HistoryStore(folder: URL.temporaryDirectory.appending(path: "VistazoTests-\(UUID().uuidString)"))
        let session = SessionPool(settings: Self.settings(), history: store).new(capture: try #require(ImageFile.png(picture)))
        session.attach(picture)
        session.replace(session.pending[0].id, with: result)
        #expect(session.pending.map(\.image.width) == [result.width])
    }

    @Test func captureAndAskPutsTheCursorInTheQuestion() async throws {
        let settings = Self.settings()
        let capture = CaptureSession(captures: [model.capture], wholeScreen: false, asking: true, settings: settings,
                                     onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: {})
        let canvas = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas)
        try await Task.sleep(for: .milliseconds(300))
        #expect(canvas.window?.firstResponder === canvas)
        canvas.model.region = CGRect(x: 100, y: 100, width: 300, height: 200)
        for _ in 0..<50 where !(canvas.window?.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(canvas.model.isAsking && canvas.window?.firstResponder is NSTextView)
        // Only this time.
        #expect(!settings.showsAsk)
        capture.close()
    }

    /// The box stays open from one capture to the next, and so does the cursor in it.
    @Test func anOpenQuestionBoxTakesTheCursorAndLeavesTheKeysToTheCapture() async throws {
        let settings = Self.settings()
        settings.showsAsk = true
        var ended = false
        let capture = CaptureSession(captures: [model.capture], wholeScreen: false, settings: settings,
                                     onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
        let canvas = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas)
        let window = try #require(canvas.window)
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        canvas.model.region = CGRect(x: 100, y: 100, width: 300, height: 200)
        for _ in 0..<50 where !canvas.isAwaitingQuestion { try await Task.sleep(for: .milliseconds(20)) }
        #expect(canvas.isAwaitingQuestion)
        // Empty: the arrows move the area and ⌘A takes the whole screen.
        window.sendEvent(key(124, "\u{F703}"))
        #expect(canvas.model.region?.minX == 101)
        #expect(window.performKeyEquivalent(with: key(0, "a", .command)) && canvas.model.region == canvas.model.bounds)
        // Written: they belong to the text.
        (window.firstResponder as? NSTextView)?.insertText("Hi", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!canvas.isAwaitingQuestion)
        canvas.model.region = CGRect(x: 100, y: 100, width: 300, height: 200)
        window.sendEvent(key(123, "\u{F702}"))
        #expect(canvas.model.region?.minX == 100)
        window.sendEvent(key(53, "\u{1B}"))
        #expect(!ended && window.firstResponder === canvas)
        capture.close()

        // With nothing written, Esc closes at once.
        ended = false
        let other = CaptureSession(captures: [model.capture], wholeScreen: false, settings: settings,
                                   onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
        let second = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas)
        second.model.region = CGRect(x: 100, y: 100, width: 300, height: 200)
        for _ in 0..<50 where !second.isAwaitingQuestion { try await Task.sleep(for: .milliseconds(20)) }
        second.escape()
        #expect(ended)
        other.close()
    }

    /// The real menu, with the pointer over a model.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func menuSnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        let settings = Self.settings()
        [Provider.openai, .chatgpt, .google, .deepseek].forEach { settings[$0].hasKey = false }
        settings.modelID = "opencode-go/step-5"
        let local = LocalModels(settings: settings, offered: LocalModel.catalog, folder: URL.temporaryDirectory.appending(path: "none"), engines: [:])
        let window = NSWindow(contentRect: CGRect(x: 200, y: 700, width: 500, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HStack {
            ModelPicker(settings: settings, local: local) {}.fixedSize()
            Menu("GPT-6.2 Sol") { Button("One") {} }.fixedSize()
        }.padding())
        window.level = .floating
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(500))
        defer { window.orderOut(nil) }
        try Self.picture(of: window.windowNumber, folder.appending(path: "m-button.png"))
        func find(_ v: NSView) -> NSPopUpButton? { v as? NSPopUpButton ?? v.subviews.lazy.compactMap(find).first }
        let button = try #require(find(window.contentView!)), menu = try #require(button.menu)
        for look in ["light", "dark"] {
            NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
            func own() -> [Int] {
                (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                    .filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }.compactMap { $0[kCGWindowNumber as String] as? Int }
            }
            let before = Set(own())
            let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let item = menu.items.first(where: { $0.title == "Claude Haiku 5.5" }) { ModelRow.refresh(menu, highlighted: item) }
                    RunLoop.current.run(mode: .eventTracking, before: .now + 0.2)
                    for (i, w) in own().filter({ !before.contains($0) }).enumerated() { try? Self.picture(of: w, folder.appending(path: "m-\(look)-\(i).png")) }
                    menu.cancelTracking()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            button.performClick(nil)
        }
        NSApp.appearance = nil
    }

    @Test func automaticMasksAreOneUndoStepAndBlockEarlyExport() async throws {
        model.region = CGRect(x: 10, y: 10, width: 300, height: 150)
        model.hideSensitiveText { _ in
            [CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.1), CGRect(x: 0.2, y: 0.7, width: 0.5, height: 0.1)]
        }
        #expect(model.scan == .running && model.render() == nil)
        for _ in 0..<100 where model.scan == .running { await Task.yield() }
        #expect(model.scan == .review && model.document.annotations.count == 2)
        #expect(model.document.annotations.allSatisfy { $0.isMask })
        // One box that was a mistake can go without losing the rest, and keeps its look.
        model.select(model.document.annotations[0].id)
        model.style.width += 1
        model.deleteSelected()
        #expect(model.document.annotations.count == 1 && model.document.annotations[0].style.filled)
        model.undo()
        #expect(model.document.annotations.count == 2)
        model.undo()
        #expect(model.document.annotations.isEmpty)
        model.redo()
        #expect(model.document.annotations.count == 2)
        model.hideSensitiveText { _ in [CGRect(x: 0, y: 0, width: 1, height: 1)] }
        model.region = model.bounds
        for _ in 0..<100 where model.scan == .running { await Task.yield() }
        #expect(model.scan == .changed && model.document.annotations.count == 2)
    }

    @Test func visionFindsSyntheticAccount() async throws {
        let lines = try await SensitiveText.detect(Self.wallpaper(1600, 900))
        #expect(!lines.isEmpty)
    }

    @Test func capturePassesPrivateChoiceBeforeSending() throws {
        var hidden = false
        let capture = CaptureSession(captures: [model.capture], wholeScreen: false, settings: Self.settings(),
                                     onAsk: { _, _, _, _, value in hidden = value }, onSettings: {}, onEnd: {})
        defer { capture.close() }
        let editor = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas.model)
        editor.region = CGRect(x: 10, y: 10, width: 200, height: 120)
        editor.privateChat = true
        editor.perform(.ask("Example"))
        #expect(hidden)
    }

    @Test func quickQuestionsPersistAndKeepDraft() throws {
        let suite = "VistazoTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.quickQuestions.count == 4 && settings.quickQuestions.allSatisfy(\.isReady))
        let quick = QuickQuestion(title: "Check", prompt: "Check the totals.")
        settings.quickQuestions = [quick]
        #expect(AppSettings(defaults: defaults).quickQuestions == [quick])
        model.perform = { _ in Issue.record("A template must never send the capture") }
        model.question = "In Spanish."
        model.insert(QuickQuestion(title: " ", prompt: "Ignore"))
        model.insert(quick)
        #expect(model.question == "In Spanish.\nCheck the totals.")
        settings.quickQuestions = []
        #expect(AppSettings(defaults: defaults).quickQuestions.isEmpty)
    }

    @Test func pinAndRestoreTheLastArea() async throws {
        let settings = Self.settings()
        let pins = PinnedCaptures.shared
        let count = pins.windows.count
        defer { Array(pins.windows.dropFirst(count)).forEach { $0.close() } }
        func start(reuse: Bool = false) -> CaptureSession {
            CaptureSession(captures: [model.capture], wholeScreen: false, reuseRegion: reuse, settings: settings,
                           onAsk: { _, _, _, _, _ in Issue.record("Unexpected send") }, onSettings: {}, onEnd: {})
        }
        func active() throws -> CanvasView {
            try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas)
        }
        let region = CGRect(x: 30, y: 40, width: 320, height: 180)
        let first = start()
        defer { first.close() }
        let editor = try active()
        editor.model.region = region
        #expect(editor.command("p", shift: false))
        #expect(settings.lastRegion?.rect == region && pins.windows.count == count + 1)
        let pinned = try #require(pins.windows.last)
        #expect(pinned.level == .floating && pinned.isVisible && !pinned.hidesOnDeactivate)
        #expect(pinned.styleMask.contains(.resizable))
        if let folder = ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] {
            try await shoot(pinned, URL(filePath: folder), "pinned")
        }
        pinned.close()
        #expect(pins.windows.count == count)

        let second = start(reuse: true)
        defer { second.close() }
        let restored = try active()
        #expect(restored.model.region == region)
        restored.model.region = restored.model.bounds
        #expect(CaptureRegion(restored.model) == nil)
        restored.model.perform(.cancel)
        #expect(settings.lastRegion?.rect == region)
        let third = start()
        defer { third.close() }
        let fresh = try active()
        #expect(fresh.model.region == nil)
        #expect(fresh.command("r", shift: false))
        #expect(fresh.model.region == region)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_BENCHMARK"] != nil))
    func drawingWhileTypingAndDragging() {
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        model.region = CGRect(x: 100, y: 100, width: 600, height: 400)
        model.document.add(Annotation(tool: .arrow, points: [CGPoint(x: 150, y: 150), CGPoint(x: 500, y: 400)], style: InkStyle()))
        func median(_ change: (Int) -> Void) -> Duration {
            (0..<40).map { i in
                change(i)
                return ContinuousClock().measure {
                    canvas.refresh()
                    panel.displayIfNeeded()
                    CATransaction.flush()
                }
            }.sorted()[20]
        }
        _ = median { _ in }
        print("BENCH typing a question", median { model.question = String(repeating: "x", count: $0) })
        model.isDragging = true
        print("BENCH moving the area", median { model.region?.origin.x = 100 + CGFloat($0) * 5 })
    }

    @Test func theClipboardHasTheImageBeforeItIsEncoded() throws {
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally(); Toast.hide() }
        let image = Self.wallpaper(2000, 1200)
        Output.copy(image, scale: 2, to: board, screen: model.capture.screen)
        #expect(board.types?.contains(.png) == true)
        let pasted = try #require(board.data(forType: .png).flatMap(ImageFile.load))
        #expect(pasted.width == 2000 && pasted.height == 1200)
    }

    @Test func failedSaveKeepsEditorOpenForRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder); Toast.hide() }
        let settings = Self.settings()
        let blocked = folder.appending(path: "file")
        try Data().write(to: blocked)
        settings.saveFolder = blocked
        var ended = false, errors = 0
        let capture = CaptureSession(captures: [model.capture], wholeScreen: false, settings: settings,
                                     onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
        defer { capture.close() }
        capture.showSaveError = { _ in errors += 1 }
        let overlay = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible })
        let editor = overlay.canvas.model
        let region = CGRect(x: 10, y: 10, width: 100, height: 100)
        editor.region = region
        editor.perform(.save)
        await capture.saving?.value
        for action in [AcceptAction.save, .both] {
            settings.acceptAction = action
            editor.perform(.accept)
            await capture.saving?.value
        }
        #expect(errors == 3 && !ended && overlay.isVisible && editor.region == region)
        settings.saveFolder = folder
        // Twice in a row writes one file.
        editor.perform(.save)
        editor.perform(.save)
        #expect(!ended)
        await capture.saving?.value
        #expect(ended && errors == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.count == 1)
    }

    @Test func extractingTextShowsHowItGoes() async throws {
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        func start(patience: Duration = .seconds(3), _ read: @escaping (CGImage) async throws -> String) throws -> (CaptureSession, EditorModel, () -> Bool) {
            var ended = false
            let capture = CaptureSession(captures: [model.capture], wholeScreen: false, settings: Self.settings(),
                                         onAsk: { _, _, _, _, _ in }, onSettings: {}, onEnd: { ended = true })
            capture.readText = read
            capture.board = board
            capture.patience = patience
            let editor = try #require(NSApp.windows.compactMap { $0 as? OverlayPanel }.last { $0.isVisible }?.canvas.model)
            editor.region = CGRect(x: 100, y: 100, width: 300, height: 200)
            editor.perform(.extractText)
            #expect(editor.reading == .working)
            return (capture, editor, { ended })
        }
        func wait(_ done: () -> Bool) async throws { for _ in 0..<150 where !done() { try await Task.sleep(for: .milliseconds(20)) } }

        // It ends with a check, and then the editor closes.
        var (capture, editor, ended) = try start { _ in "One" }
        try await wait { editor.reading == .done }
        #expect(editor.reading == .done && !ended() && board.string(forType: .string) == "One")
        try await wait(ended)
        #expect(ended())

        // Without text there is nothing to copy, and the editor stays.
        (capture, editor, ended) = try start { _ in "" }
        try await wait { editor.reading == .nothing }
        try await wait { editor.reading == nil }
        #expect(editor.reading == nil && !ended() && board.string(forType: .string) == "One")
        capture.close()

        // Cancelling copies nothing.
        (capture, editor, ended) = try start { _ in try? await Task.sleep(for: .milliseconds(200)); return "Two" }
        editor.perform(.cancel)
        try await Task.sleep(for: .milliseconds(800))
        #expect(ended() && board.string(forType: .string) == "One")

        // A slow reader may ignore cancellation and return after the handover deadline.
        (capture, editor, ended) = try start(patience: .milliseconds(100)) { _ in
            try? await Task.sleep(for: .milliseconds(400))
            return "Cancelled"
        }
        try await Task.sleep(for: .milliseconds(30))
        editor.perform(.cancel)
        Output.copy("New", to: board)
        try await Task.sleep(for: .milliseconds(600))
        #expect(ended() && board.string(forType: .string) == "New")

        // The user copied something else after the overlay closed.
        (capture, editor, ended) = try start(patience: .milliseconds(100)) { _ in
            try await Task.sleep(for: .milliseconds(400))
            return "Late"
        }
        try await wait(ended)
        Output.copy("One", to: board)
        try await Task.sleep(for: .milliseconds(600))
        #expect(ended() && board.string(forType: .string) == "One")

        // When it takes long the screen is given back, and the text arrives all the same.
        (capture, editor, ended) = try start(patience: .milliseconds(100)) { _ in try? await Task.sleep(for: .seconds(1)); return "Four" }
        try await wait(ended)
        #expect(ended() && board.string(forType: .string) == "One")
        for _ in 0..<100 where board.string(forType: .string) != "Four" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(board.string(forType: .string) == "Four")
        Toast.hide()
    }

    @Test func readsText() async throws {
        TextRecognition.prepare()
        let text = try await TextRecognition.read(Self.wallpaper(1600, 900))
        #expect(text.contains("Invoice 2026-118") && text.contains("Total"))
    }

    // MARK: Pictures for the README: VISTAZO_SNAPSHOTS=folder swift test --filter snapshots

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func questionBarSnapshot() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        let settings = Self.settings()
        settings.webSearch = true
        model.region = CGRect(x: 0, y: 0, width: 600, height: 400)
        model.isAsking = true
        try await shoot(ActionsBar(model: model, settings: settings), folder, "ask-bar")
        model.setPrivateChat(true)
        model.insert(settings.quickQuestions[0])
        try await shoot(ActionsBar(model: model, settings: settings), folder, "ask-private")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"] != nil))
    func snapshots() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["VISTAZO_SNAPSHOTS"]!)
        NSApplication.shared.setActivationPolicy(.accessory)
        // VISTAZO_LOOK=light or dark, instead of the one of the Mac.
        NSApp.appearance = ProcessInfo.processInfo.environment["VISTAZO_LOOK"].flatMap { NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua) }
        defer { NSApp.appearance = nil }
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
        try await shoot(ChatView(session: pool.session(for: c), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 560), folder, "4-chat")
        try await shoot(ChatView(session: pool.new(capture: nil), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 560), folder, "4-new")
        settings.webSearch = true
        var found = c
        found.id = UUID()
        found.messages[1].sources = [WebSource("https://bun.sh/blog", title: "Bun", number: 1)!, WebSource("https://en.wikipedia.org/wiki/Bun", title: "Bun", number: 3)!]
        try await shoot(ChatView(session: ChatSession(conversation: found, captureData: nil, isSaved: true, settings: settings, history: store), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 400), folder, "4-search")
        try await shoot(Form { SearchSection(settings: settings) }.formStyle(.grouped).frame(width: 580, height: 260), folder, "9-search")
        _ = mathFonts
        var rich = c
        rich.id = UUID()
        rich.messages[1].text = """
        ## Para tu Mac de 16 GB

        | Modelo | Para qué lo probaría | Formato y tamaño |
        |---|---|---|
        | **MiniCPM5-2B** | Programación y tareas con herramientas; el más interesante. | **GGUF Q4_K_M: 1,56 GB**. También en MLX. ([huggingface.co](https://huggingface.co/a)) |
        | **Qwen3.5-4B** | Uso general, código e imágenes. | `MLX 4-bit`: ~2,9 GB |

        1. **Prueba el primero.** Con $n$ capas usa $O(n^2)$ y \\(\\frac{a}{b}\\).
           - Sin conexión
           - [x] Con imágenes
        2. Después el otro

        \\[ x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a} \\]

        > El tamaño no es toda la memoria.

        ```python
        print("hola")
        ```
        """
        try await shoot(ChatView(session: ChatSession(conversation: rich, captureData: nil, isSaved: true, settings: settings, history: store), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 860), folder, "4-rich")
        try await shoot(ChatView(session: ChatSession(conversation: rich, captureData: nil, isSaved: true, settings: settings, history: store), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 820, height: 700), folder, "4-rich-wide")
        let more = pool.new(capture: capture)
        more.attach(Self.note("Parking 7734"))
        more.attach(Self.note("Second"))
        try await shoot(ChatView(session: more, settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 400), folder, "4-attached")
        for (name, id) in [("4-edit", more.pending[0].id), ("4-large", nil)] {
            try await shoot(ChatView(session: pool.session(for: c), settings: settings, takeCapture: {}, viewing: .init(image: ImageFile.load(capture)!, pendingID: id), openSettings: {})
                .frame(width: 440, height: 560), folder, name)
        }
        var added = c
        added.id = UUID()
        added.messages.append(ChatMessage(role: .user, text: "And this one?", images: ["b.png"]))
        try store.save(added, capture: capture, images: ["b.png": ImageFile.png(Self.note("Parking 7734"))!])
        try await shoot(ChatView(session: pool.session(for: added), settings: settings, takeCapture: {}, openSettings: {}).frame(width: 440, height: 560), folder, "4-added")
        store.delete([added.id])
        try await shoot(HistoryView(history: store, settings: settings, pool: pool) {}.frame(width: 900, height: 560), folder, "5-history")
        try await shoot(GeneralSettings(settings: settings) { _ in }.frame(width: 580, height: 500), folder, "6-general")
        try await shoot(ModelsSettings(settings: settings).frame(width: 580, height: 500), folder, "7-providers")
        settings[.chatgpt].hasKey = false
        try await shoot(ModelsSettings(settings: settings, provider: .chatgpt).frame(width: 580, height: 500), folder, "9-chatgpt")
        try await shoot(ModelsSettings(settings: settings, provider: .opencodeGo).frame(width: 580, height: 500), folder, "9-opencode")
        let local = LocalModels(settings: settings, offered: LocalModel.catalog + LocalModel.readers, folder: URL.temporaryDirectory.appending(path: "none"), engines: [:])
        try await shoot(Form { LocalSection(settings: settings, local: local) }.formStyle(.grouped).frame(width: 580, height: 300), folder, "9-local")
        try await shoot(Form { LocalSection(settings: settings, local: local, showsMore: true) }.formStyle(.grouped).frame(width: 580, height: 1700), folder, "9-local-more")
        try await shoot(Form { ReaderSection(settings: settings, local: local) }.formStyle(.grouped).frame(width: 580, height: 300), folder, "9-readers")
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
        for i in Array(tabs.tabViewItems.indices) + [0] {
            tabs.selectedTabViewItemIndex = i
            try await Task.sleep(for: .milliseconds(500))
            let page = try #require(tabs.tabViewItems[i].viewController?.view)
            let frame = page.convert(page.bounds, to: nil)
            let size = try #require(tabs.tabViewItems[i].viewController?.preferredContentSize)
            #expect(size.width == SettingsWindow.width && abs(frame.width - size.width) < 1 && abs(frame.height - size.height) < 1, "tab \(i): \(frame)")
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
        try Self.picture(of: window.windowNumber, folder.appending(path: name + ".png"))
    }

    static func picture(of window: Int, _ file: URL) throws {
        // A process may read its own windows without the screen recording permission. The call is
        // no longer in the SDK, so look it up by name.
        typealias Shot = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let image = unsafeBitCast(symbol, to: Shot.self)(.null, 1 << 3, UInt32(window), 1 << 0)
        let png = try #require(image.flatMap { ImageFile.png($0.takeRetainedValue(), scale: 2) })
        try png.write(to: file)
    }
}
