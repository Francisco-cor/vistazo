import AppKit
import Combine
import SwiftUI

/// The frozen screen, the region and the annotations. Handles the mouse and the keyboard.
final class CanvasView: NSView, NSTextViewDelegate {
    let model: EditorModel
    /// Inside a window: the tools are outside, and there is always a region, the whole picture at first.
    let isEmbedded: Bool
    private var watcher: AnyCancellable?
    private let toolsBar: BarHost
    private let actionsBar: BarHost
    private let canReuseRegion: Bool
    private var hovered: CGRect?
    private var pointer: CGPoint?
    private let swatch = SwatchView()
    /// The last color that was copied.
    private var copiedHex: String?
    /// The tests change it.
    var board = NSPasteboard.general
    private var editor: NSTextView?
    private var editedID: UUID?
    private var drag: Drag = .none

    private enum Drag {
        case none
        case newRegion(from: CGPoint)
        case moveRegion(offset: CGSize)
        case resizeRegion(RegionGrip, original: CGRect)
        case draw(Annotation)
        case moveAnnotation(Annotation, from: CGPoint, started: Bool)
        case resizeAnnotation(Annotation, grip: Int, started: Bool)
    }

    init(model: EditorModel, settings: AppSettings, isEmbedded: Bool = false) {
        self.model = model
        self.isEmbedded = isEmbedded
        canReuseRegion = settings.lastRegion?.matches(model) == true
        toolsBar = BarHost(rootView: AnyView(ToolsBar(model: model)))
        actionsBar = BarHost(rootView: AnyView(ActionsBar(model: model, settings: settings)))
        super.init(frame: model.bounds)

        // The capture sits in its own layer, so that moving the mouse never redraws it.
        let still = NSView(frame: bounds)
        still.wantsLayer = true
        still.layer?.contents = model.capture.image
        still.layer?.contentsGravity = .resize
        let ink = InkView(frame: bounds) { [unowned self] in drawOverlay($0) }
        for view in [still, ink] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        toolsBar.isHidden = isEmbedded
        actionsBar.isHidden = isEmbedded
        addSubview(toolsBar)
        addSubview(actionsBar)
        swatch.isHidden = true
        addSubview(swatch)

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        // `objectWillChange` fires before the change, so look at the model on the next turn.
        watcher = model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let hit, hit.isDescendant(of: toolsBar) || hit.isDescendant(of: actionsBar) || (editor.map(hit.isDescendant) ?? false) { return hit }
        return hit == nil ? nil : self
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        // The display link keeps the view alive.
        if new == nil { stopHolding() }
    }

    func refresh() {
        subviews.first { $0 is InkView }?.needsDisplay = true
        needsLayout = true
        updateCursor()
        updateSwatch()
        // The question box had the keyboard and is gone.
        if !model.isAsking, let window, window.firstResponder === window { window.makeFirstResponder(self) }
    }

    // MARK: Bars

    override func layout() {
        super.layout()
        if isEmbedded {
            subviews.prefix(2).forEach { $0.frame = bounds }
            return
        }
        guard let region = model.region, !model.isDragging else {
            toolsBar.isHidden = true
            actionsBar.isHidden = true
            return
        }
        let insets = model.capture.screen.safeAreaInsets
        let area = CGRect(x: 10, y: insets.top + 10, width: bounds.width - 20, height: bounds.height - insets.top - 20)
        let place = Geometry.placeBars(region: region, area: area, tools: toolsBar.fittingSize, actions: actionsBar.fittingSize)
        toolsBar.frame = place.tools
        actionsBar.frame = place.actions
        toolsBar.isHidden = false
        actionsBar.isHidden = false
        if model.asksFirst {
            model.asksFirst = false
            DispatchQueue.main.async { [weak self] in _ = self?.focusQuestion() }
        }
    }

    // MARK: Drawing

    private func drawOverlay(_ ctx: CGContext) {
        var shown = model.document.annotations.filter { $0.id != editedID }
        if case .draw(let a) = drag { shown.insert(a, at: shown.firstIndex(where: \.isMask) ?? shown.endIndex) }
        model.shownTranslation.forEach { model.renderer.draw($0, in: ctx) }
        Renderer.inOrder(shown).forEach { model.renderer.draw($0, in: ctx) }
        model.renderer.keepEffects(of: shown)

        let focus = model.region ?? hovered
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
        // Rectangles, because filling a path with a hole takes much longer over a whole display.
        // Without smoothing and in whole pixels, or a faint line would show where they meet.
        ctx.setShouldAntialias(false)
        ctx.fill(focus.map { Geometry.around(backingAlignedRect($0, options: .alignAllEdgesNearest), in: bounds) } ?? [bounds])
        ctx.setShouldAntialias(true)

        let accent = NSColor.controlAccentColor.cgColor
        if let focus {
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(model.region == nil ? 3 : 1.5)
            ctx.stroke(focus)
        }
        if let region = model.region, model.tool == .region {
            RegionGrip.allCases.forEach { drawGrip($0.position(in: region), radius: 5.5, in: ctx) }
        }
        if let id = model.selectedID, let a = model.document[id] {
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(a.frame.insetBy(dx: -6, dy: -6))
            ctx.setLineDash(phase: 0, lengths: [])
            a.grips.forEach { drawGrip($0, radius: 4.5, in: ctx) }
        }
        if model.region == nil { drawHint(ctx) }
        if model.isDragging, let region = model.region, model.tool == .region { drawSize(region, in: ctx) }
    }

    private func drawGrip(_ p: CGPoint, radius: CGFloat, in ctx: CGContext) {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(NSColor.controlAccentColor.cgColor)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: r)
    }

    private func drawHint(_ ctx: CGContext) {
        guard pointer != nil else { return }
        let text = canReuseRegion
            ? String(localized: "Drag to select · Click or Tab for a window · ⌘R last area · ⌘A whole screen · Esc to cancel")
            : String(localized: "Drag to select an area · Click or Tab for a window · ⌘A whole screen · Esc to cancel")
        drawLabel(text, center: CGPoint(x: bounds.midX, y: bounds.height - 90), in: ctx)
    }

    private func drawSize(_ region: CGRect, in ctx: CGContext) {
        let below = region.maxY + 18
        drawLabel(model.pixelSize, center: CGPoint(x: region.midX, y: below < bounds.height - 14 ? below : region.maxY - 18), in: ctx)
    }

    private func drawLabel(_ text: String, center: CGPoint, in ctx: CGContext) {
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = label.size()
        let box = CGRect(x: center.x - size.width / 2 - 10, y: center.y - size.height / 2 - 5, width: size.width + 20, height: size.height + 10)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.75))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil))
        ctx.fillPath()
        label.draw(at: CGPoint(x: box.minX + 10, y: box.minY + 5))
    }

    // MARK: Mouse

    private func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    private func near(_ p: CGPoint, _ q: CGPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) <= 9 }

    override func mouseEntered(with event: NSEvent) { if !isEmbedded { window?.makeKey() } }
    override func mouseExited(with event: NSEvent) {
        pointer = nil
        hovered = nil
        refresh()
    }
    override func mouseMoved(with event: NSEvent) {
        let p = location(event)
        let isFirst = pointer == nil
        pointer = p
        let window = model.region == nil ? model.capture.windows.first { $0.contains(p) }?.intersection(bounds) : hovered
        // Drawing covers the whole display, so only when something changes.
        if model.region == nil, isFirst || window != hovered {
            hovered = window
            refresh()
        } else {
            updateCursor()
            updateSwatch()
        }
    }

    override func mouseDown(with event: NSEvent) {
        stopHolding()
        let p = location(event)
        pointer = p
        window?.makeKey()
        commitText()
        window?.makeFirstResponder(self)
        model.activated()

        switch model.tool {
        case .region:
            if let region = model.region {
                if let grip = RegionGrip.allCases.first(where: { near(p, $0.position(in: region)) }) {
                    drag = .resizeRegion(grip, original: region)
                    return
                }
                if region.contains(p) {
                    if event.clickCount == 2 { model.perform(.accept); return }
                    drag = .moveRegion(offset: CGSize(width: p.x - region.minX, height: p.y - region.minY))
                    return
                }
            }
            drag = .newRegion(from: p)
        case .move:
            if let id = model.selectedID, let a = model.document[id], let grip = a.grips.firstIndex(where: { near(p, $0) }) {
                drag = .resizeAnnotation(a, grip: grip, started: false)
                return
            }
            let hit = model.document.topmost(at: p)
            model.select(hit?.id)
            guard let hit else { return }
            if event.clickCount == 2, hit.tool == .text {
                beginText(hit, isNew: false)
            } else {
                drag = .moveAnnotation(hit, from: p, started: false)
            }
        case .text:
            beginText(Annotation(tool: .text, points: [CGPoint(x: p.x, y: p.y - model.style.fontSize * 0.6)], style: model.style), isNew: true)
        case .number:
            model.document.add(Annotation(tool: .number, points: [p], style: model.style, number: model.document.nextNumber))
        case .eyedropper:
            guard let color = model.renderer.color(at: p) else { return }
            Output.copy(color.hex, to: board)
            copiedHex = color.hex
            updateSwatch()
        case .pen, .highlighter:
            drag = .draw(Annotation(tool: model.tool, points: [p], style: model.style))
        default:
            drag = .draw(Annotation(tool: model.tool, points: [p, p], style: model.style))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = location(event), shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .none:
            return
        case .newRegion(let from):
            guard model.isDragging || hypot(p.x - from.x, p.y - from.y) > 4 else { return }
            hovered = nil
            model.region = Geometry.rect(from, shift ? Self.square(from, p) : p)
        case .moveRegion(let offset):
            guard let region = model.region else { return }
            model.region = Geometry.confine(CGRect(origin: CGPoint(x: p.x - offset.width, y: p.y - offset.height), size: region.size), to: bounds)
        case .resizeRegion(let grip, let original):
            model.region = grip.resize(original, to: p)
        case .draw(var a):
            if a.tool.isFreehand {
                a.points.append(p)
            } else {
                a.points[1] = !shift ? p : a.tool.isBox ? Self.square(a.start, p) : Self.snapped(a.start, p)
            }
            drag = .draw(a)
        case .moveAnnotation(let original, let from, let started):
            if !started { model.document.checkpoint() }
            var a = original
            a.translate(by: CGSize(width: p.x - from.x, height: p.y - from.y))
            model.document.replace(a)
            drag = .moveAnnotation(original, from: from, started: true)
        case .resizeAnnotation(var a, let grip, let started):
            if !started { model.document.checkpoint() }
            a.moveGrip(grip, to: p)
            model.document.replace(a)
            drag = .resizeAnnotation(a, grip: grip, started: true)
        }
        if !model.isDragging { model.isDragging = true }
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        let p = location(event)
        switch drag {
        case .newRegion where !model.isDragging:
            // A click: the window under the pointer, or the whole screen.
            if model.region == nil { model.region = model.capture.windows.first { $0.contains(p) }?.intersection(bounds) ?? bounds }
        case .newRegion, .resizeRegion:
            if let r = model.region, r.width < 4 || r.height < 4 { model.region = nil }
        case .draw(let a):
            if !a.isNegligible { model.document.add(a) }
        default:
            break
        }
        if isEmbedded, model.region == nil { model.region = bounds }
        drag = .none
        model.isDragging = false
        refresh()
    }

    private static func square(_ a: CGPoint, _ p: CGPoint) -> CGPoint {
        let side = max(abs(p.x - a.x), abs(p.y - a.y))
        return CGPoint(x: a.x + (p.x < a.x ? -side : side), y: a.y + (p.y < a.y ? -side : side))
    }

    /// Steps of 45 degrees.
    private static func snapped(_ a: CGPoint, _ p: CGPoint) -> CGPoint {
        let angle = (atan2(p.y - a.y, p.x - a.x) / (.pi / 4)).rounded() * .pi / 4
        let length = hypot(p.x - a.x, p.y - a.y)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }

    private func isOverBar(_ p: CGPoint) -> Bool { [toolsBar, actionsBar].contains { !$0.isHidden && $0.frame.contains(p) } }

    /// The color under the pointer, next to it. A view of its own, because drawing covers the whole display.
    private func updateSwatch() {
        guard model.tool == .eyedropper, let p = pointer, !isOverBar(p), let color = model.renderer.color(at: p) else { return swatch.isHidden = true }
        swatch.show(color, isCopied: color.hex == copiedHex)
        let size = swatch.frame.size, gap: CGFloat = 16
        swatch.setFrameOrigin(CGPoint(x: p.x + gap + size.width <= bounds.maxX ? p.x + gap : p.x - gap - size.width,
                                      y: p.y + gap + size.height <= bounds.maxY ? p.y + gap : p.y - gap - size.height))
        swatch.isHidden = false
    }

    private func updateCursor() {
        guard let p = pointer, window?.isKeyWindow == true else { return }
        guard !isOverBar(p) else { return NSCursor.arrow.set() }
        switch model.tool {
        case .region:
            guard let region = model.region else { return NSCursor.crosshair.set() }
            if let grip = RegionGrip.allCases.first(where: { near(p, $0.position(in: region)) }) {
                let position: NSCursor.FrameResizePosition = switch grip {
                case .topLeft: .topLeft
                case .top: .top
                case .topRight: .topRight
                case .right: .right
                case .bottomRight: .bottomRight
                case .bottom: .bottom
                case .bottomLeft: .bottomLeft
                case .left: .left
                }
                NSCursor.frameResize(position: position, directions: .all).set()
            } else {
                (region.contains(p) ? NSCursor.openHand : .crosshair).set()
            }
        case .move: NSCursor.arrow.set()
        case .text: NSCursor.iBeam.set()
        default: NSCursor.crosshair.set()
        }
    }

    // MARK: Text

    private var pendingText: Annotation?
    private var pendingTextIsNew = false

    private func beginText(_ a: Annotation, isNew: Bool) {
        pendingText = a
        pendingTextIsNew = isNew
        editedID = isNew ? nil : a.id
        let view = NSTextView(frame: CGRect(origin: a.start, size: CGSize(width: 40, height: a.style.fontSize * 1.4)))
        view.string = a.text
        view.font = .systemFont(ofSize: a.style.fontSize, weight: .semibold)
        view.textColor = a.style.color.nsColor
        view.insertionPointColor = a.style.color.nsColor
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.maxSize = CGSize(width: 10000, height: 10000)
        view.delegate = self
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.layer?.borderWidth = 1
        addSubview(view, positioned: .below, relativeTo: toolsBar)
        editor = view
        view.sizeToFit()
        window?.makeFirstResponder(view)
        refresh()
    }

    var isEditingText: Bool { editor != nil }

    func commitText() {
        guard let view = editor, var a = pendingText else { return }
        a.text = view.string
        if pendingTextIsNew { a.style = model.style }
        editor = nil
        pendingText = nil
        editedID = nil
        view.removeFromSuperview()
        window?.makeFirstResponder(self)
        if a.isNegligible {
            if !pendingTextIsNew { model.document.remove(a.id) }
        } else if pendingTextIsNew {
            model.document.add(a)
        } else if model.document[a.id] != a {
            model.document.checkpoint()
            model.document.replace(a)
        }
        refresh()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 36, 76: if model.region != nil { model.perform(.accept) }
        case 51, 117: model.deleteSelected()
        case 53 where isEmbedded: escape()
        case 48 where canPickWindow: pickWindow(backwards: event.modifierFlags.contains(.shift))
        case 123...126:
            // While it is held it moves by itself: the repetition of the keyboard is slow, and each one has its own.
            if event.isARepeat, hold != nil { return }
            let way = Self.way(event.keyCode)
            // With ⌘ down macOS never says that the arrow went up, so this cannot be held: it goes to the edge.
            if event.modifierFlags.contains(.command) {
                stopHolding()
                guard !event.isARepeat, model.region != nil, model.selectedID == nil else { return }
                let far = max(bounds.width, bounds.height)
                if event.modifierFlags.contains(.option) { resize(way.dx * far, way.dy * far) } else { nudge(way.dx * far, way.dy * far, undoable: false) }
                return
            }
            defer { startHolding(event) }
            if model.region == nil {
                // Something to start from, without the mouse.
                model.activated()
                model.region = bounds.insetBy(dx: bounds.width / 4, dy: bounds.height / 4).integral
            } else if event.modifierFlags.contains(.option), model.selectedID == nil { resize(way.dx * step, way.dy * step) } else { nudge(way.dx * step, way.dy * step, undoable: hold == nil) }
        default:
            // With the question box open, typing goes to it.
            if model.isAsking, model.region != nil, event.modifierFlags.isDisjoint(with: [.command, .control]),
               let c = event.characters?.unicodeScalars.first ?? event.charactersIgnoringModifiers?.unicodeScalars.first,
               c.value >= 32, !(0xF700...0xF8FF).contains(c.value), focusQuestion() {
                window?.firstResponder?.keyDown(with: event)
            } else if model.region != nil, !model.isDragging, !isEditingText, let tool = Tool(key: event) {
                model.tool = tool
            } else { super.keyDown(with: event) }
        }
    }

    private var questionHasFocus: Bool { model.isAsking && !isEditingText && window?.firstResponder is NSTextView }

    /// The cursor is in the question, but there is nothing written, so the shortcuts are for the capture.
    var isAwaitingQuestion: Bool {
        guard questionHasFocus, let text = window?.firstResponder as? NSTextView else { return false }
        return text.string.isEmpty && !text.hasMarkedText()
    }

    /// Puts the cursor at the end of the question.
    private func focusQuestion() -> Bool {
        func field(_ v: NSView) -> NSView? {
            if (v as? NSTextField)?.isEditable == true || (v as? NSTextView)?.isEditable == true { return v }
            return v.subviews.lazy.compactMap(field).first
        }
        guard let field = field(actionsBar), window?.makeFirstResponder(field) == true, let text = window?.firstResponder as? NSTextView else { return false }
        text.moveToEndOfDocument(nil)
        return true
    }

    /// The windows of this display, front to back.
    private var windows: [CGRect] {
        var out: [CGRect] = []
        for w in model.capture.windows.map({ $0.intersection(bounds) }) where !w.isEmpty && !out.contains(w) { out.append(w) }
        return out
    }
    /// While choosing the area. Later Tab belongs to the buttons.
    var canPickWindow: Bool {
        guard !isEmbedded, !windows.isEmpty else { return false }
        return model.region.map { windows.contains($0) && model.document.annotations.isEmpty && model.translationState == .idle } ?? true
    }
    private func pickWindow(backwards: Bool) {
        let all = windows, now = model.region.flatMap(all.firstIndex)
        model.activated()
        model.region = all[now.map { ($0 + (backwards ? all.count - 1 : 1)) % all.count } ?? (backwards ? all.count - 1 : 0)]
    }

    /// Moves the lower right corner.
    private func resize(_ dx: CGFloat, _ dy: CGFloat) {
        guard var r = model.region else { return }
        r.size.width = max(10, min(r.width + dx, bounds.maxX - r.minX))
        r.size.height = max(10, min(r.height + dy, bounds.maxY - r.minY))
        model.region = r
    }

    // MARK: Held arrows

    /// The arrows that are down, and what is left of a point.
    private struct Hold {
        var keys: Set<UInt16>
        var modifiers: NSEvent.ModifierFlags
        var time = 0.0
        var rest = CGVector.zero
    }
    private var hold: Hold?
    private var ticks: CADisplayLink?
    /// A short press is one step, and never the start of a movement.
    static let holdDelay = 0.22

    private static func way(_ key: UInt16) -> CGVector {
        switch key { case 123: CGVector(dx: -1, dy: 0); case 124: CGVector(dx: 1, dy: 0); case 125: CGVector(dx: 0, dy: 1); default: CGVector(dx: 0, dy: -1) }
    }

    private func startHolding(_ event: NSEvent) {
        if hold == nil { hold = Hold(keys: [event.keyCode], modifiers: event.modifierFlags) } else { hold?.keys.insert(event.keyCode) }
        guard ticks == nil else { return }
        ticks = displayLink(target: self, selector: #selector(tick))
        ticks?.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) { moveHeld(for: link.targetTimestamp - link.timestamp) }

    /// Slow at first, to be exact, and across a display in about a second and a half.
    func moveHeld(for seconds: Double) {
        guard var h = hold else { return }
        // Seconds without a frame are not a jump.
        let seconds = min(seconds, 0.05)
        h.time += seconds
        defer { if hold != nil { hold = h } }
        guard h.time > Self.holdDelay else { return }
        if !model.isDragging {
            // As with the mouse: the bars would only follow it late.
            window?.makeFirstResponder(self)
            model.isDragging = true
        }
        let speed = min(2000, 150 + 1600 * (h.time - Self.holdDelay)) * (h.modifiers.contains(.shift) ? 2 : 1)
        for way in h.keys.map(Self.way) {
            h.rest.dx += way.dx * speed * seconds
            h.rest.dy += way.dy * speed * seconds
        }
        let dx = h.rest.dx.rounded(.towardZero), dy = h.rest.dy.rounded(.towardZero)
        guard dx != 0 || dy != 0 else { return }
        h.rest.dx -= dx
        h.rest.dy -= dy
        if h.modifiers.contains(.option), model.selectedID == nil { resize(dx, dy) } else { nudge(dx, dy, undoable: false) }
    }

    override func keyUp(with event: NSEvent) {
        guard (123...126).contains(event.keyCode) else { return super.keyUp(with: event) }
        hold?.keys.remove(event.keyCode)
        if hold?.keys.isEmpty != false { stopHolding() }
    }
    override func flagsChanged(with event: NSEvent) {
        hold?.modifiers = event.modifierFlags
        // With ⌘ down, macOS does not say when another key goes up.
        if event.modifierFlags.contains(.command) { stopHolding() }
        super.flagsChanged(with: event)
    }

    /// Also when the window loses the keyboard, because then nobody says that the key went up.
    func stopHolding() {
        ticks?.invalidate()
        ticks = nil
        guard hold != nil else { return }
        hold = nil
        if case .none = drag { model.isDragging = false }
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat, undoable: Bool) {
        if let id = model.selectedID, var a = model.document[id] {
            // All of a held key is one step to undo.
            if undoable { model.document.checkpoint() }
            a.translate(by: CGSize(width: dx, height: dy))
            model.document.replace(a)
        } else if let region = model.region {
            model.region = Geometry.confine(region.offsetBy(dx: dx, dy: dy), to: bounds)
        }
    }

    /// Editor shortcuts with ⌘. Returns false when the key is not one of them.
    func command(_ key: String, shift: Bool) -> Bool {
        switch key {
        case "r": model.perform(.reuseRegion)
        case "t": if model.region != nil, CaptureTranslation.isAvailable { model.perform(.translate) }
        case "p": if model.region != nil { model.perform(.pin) }
        case "a": model.region = bounds; model.activated()
        case "z": shift ? model.redo() : model.undo()
        case "c": if model.region != nil { model.perform(.copy) }
        case "s": if model.region != nil { model.perform(shift ? .saveAs : .save) }
        case "\r":
            guard model.region != nil else { break }
            if model.isAttaching { model.perform(.accept) }
            else if !model.isAsking || questionHasFocus || !focusQuestion() {
                model.toggleAsking()
                if !model.isAsking { window?.makeFirstResponder(self) }
            }
        case ",": model.perform(.openSettings)
        default: return false
        }
        return true
    }

    /// A display's panel sends the shortcuts itself; inside a window only these make sense.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEmbedded, event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if event.keyCode == 36 { model.perform(.accept); return true }
        guard !isEditingText, let key = event.charactersIgnoringModifiers?.lowercased(), ["a", "z"].contains(key) else { return false }
        return command(key, shift: event.modifierFlags.contains(.shift))
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation) else { return false }
        commitText()
        return true
    }

    /// Esc closes one thing at a time.
    func escape() {
        if isEditingText { commitText() }
        else if questionHasFocus, !isAwaitingQuestion { window?.makeFirstResponder(self) }
        else if model.selectedID != nil { model.select(nil) }
        else { model.perform(.cancel) }
    }
}

/// Transparent layer above the still.
private final class InkView: NSView {
    private let paint: (CGContext) -> Void
    init(frame: CGRect, paint: @escaping (CGContext) -> Void) {
        self.paint = paint
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if let ctx = NSGraphicsContext.current?.cgContext { paint(ctx) }
    }
}

/// A color and how it is written.
final class SwatchView: NSView {
    private var color: InkColor?
    private(set) var text = ""
    override var isFlipped: Bool { true }

    func show(_ new: InkColor, isCopied: Bool) {
        let words = isCopied ? new.hex + " · " + String(localized: "Copied") : new.hex
        guard new != color || words != text else { return }
        (color, text) = (new, words)
        setFrameSize(CGSize(width: ceil(label.size().width) + 44, height: 30))
        needsDisplay = true
    }

    private var label: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        NSColor(white: 0, alpha: 0.8).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        let dot = NSBezierPath(roundedRect: CGRect(x: 6, y: 6, width: 22, height: 18), xRadius: 4, yRadius: 4)
        color.nsColor.setFill()
        dot.fill()
        NSColor(white: 1, alpha: 0.6).setStroke()
        dot.stroke()
        label.draw(at: CGPoint(x: 36, y: (bounds.height - label.size().height) / 2))
    }
}

/// Hosts a bar and asks for a new layout when its content changes size.
final class BarHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }
}
