import AppKit
import UniformTypeIdentifiers

/// A borderless panel can take the keyboard only if it says so.
final class OverlayPanel: NSPanel {
    let canvas: CanvasView

    init(model: EditorModel, settings: AppSettings) {
        canvas = CanvasView(model: model, settings: settings)
        super.init(contentRect: model.capture.screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the menu bar and the Dock, but not above the menus the bars open.
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        hasShadow = false
        backgroundColor = .black
        contentView = canvas
        setFrame(model.capture.screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        canvas.stopHolding()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            return canvas.escape()
        }
        // The key may go up in the question, after going down here.
        if event.type == .keyUp, (123...126).contains(event.keyCode) { canvas.keyUp(with: event) }
        if event.type == .flagsChanged, firstResponder !== canvas { canvas.flagsChanged(with: event) }
        // Delete and the arrows have nothing to do in an empty question.
        if event.type == .keyDown, [51, 117, 123, 124, 125, 126].contains(event.keyCode) || event.keyCode == 48 && canvas.canPickWindow, canvas.isAwaitingQuestion { return canvas.keyDown(with: event) }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isWaiting = canvas.isAwaitingQuestion, isPaste = event.charactersIgnoringModifiers?.lowercased() == "v"
        if !isWaiting || isPaste, event.performTextEditing(in: self) { return true }
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        if flags == .command, !(firstResponder is NSTextView) || isWaiting || event.keyCode == 36,
           let key = event.keyCode == 36 ? "\r" : event.charactersIgnoringModifiers?.lowercased(),
           canvas.command(key, shift: event.modifierFlags.contains(.shift)) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

extension NSEvent {
    /// The app has no visible menu bar, so ⌘C, ⌘V and the rest have to reach text fields from here.
    @MainActor func performTextEditing(in window: NSWindow) -> Bool {
        guard type == .keyDown, let text = window.firstResponder as? NSTextView,
              modifierFlags.intersection([.command, .option, .control]) == .command else { return false }
        let shift = modifierFlags.contains(.shift)
        switch charactersIgnoringModifiers?.lowercased() {
        case "x": text.cut(nil)
        case "c": text.copy(nil)
        case "v":
            // A picture is not for the text field; the conversation takes it.
            guard !NSPasteboard.general.hasOnlyPictures else { return false }
            text.pasteAsPlainText(nil)
        case "a": text.selectAll(nil)
        case "z": shift ? text.undoManager?.redo() : text.undoManager?.undo()
        default: return false
        }
        return true
    }
}

extension NSPasteboard {
    var hasOnlyPictures: Bool { string(forType: .string) == nil && !pictures.isEmpty }
    /// Copied images, or image files copied in Finder.
    var pictures: [Data] {
        let files = readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]) as? [URL] ?? []
        if !files.isEmpty { return files.compactMap { try? Data(contentsOf: $0) } }
        return [.png, .tiff].lazy.compactMap { self.data(forType: $0) }.first.map { [$0] } ?? []
    }
}

/// Coordinates in points relative to the display's upper left. No pixels are retained.
struct CaptureRegion: Equatable {
    let display: CGDirectDisplayID
    let size: CGSize
    let rect: CGRect

    @MainActor init?(_ model: EditorModel) {
        guard let id = model.capture.screen.displayID, let region = model.region,
              !region.isEmpty, model.bounds.contains(region), region != model.bounds else { return nil }
        display = id
        size = model.bounds.size
        rect = region
    }

    @MainActor func matches(_ model: EditorModel) -> Bool {
        model.capture.screen.displayID == display && model.bounds.size == size
    }
}

/// One capture, from the frozen screen to whatever the user does with it.
@MainActor
final class CaptureSession {
    private let settings: AppSettings
    private let onAsk: (CGImage, CGFloat, String, CGRect, Bool) -> Void
    private let onAttach: ((CGImage, CGFloat) -> Void)?
    private let onSettings: () -> Void
    private let onEnd: () -> Void
    private var panels: [(model: EditorModel, panel: OverlayPanel)] = []
    private var cancelExtraction: (() -> Void)?
    private(set) var saving: Task<Void, Never>?
    var showSaveError: (Error) -> Void = { NSAlert(error: $0).runModal() }
    /// The tests change these.
    var readText: (CGImage) async throws -> String
    var board = NSPasteboard.general
    /// How long the screen stays frozen while the text is being read.
    var patience = Duration.seconds(3)

    /// `asking` opens the question box this time, however the user left it.
    init(captures: [DisplayCapture], wholeScreen: Bool, reuseRegion: Bool = false, asking: Bool = false, settings: AppSettings,
         onAsk: @escaping (CGImage, CGFloat, String, CGRect, Bool) -> Void, onAttach: ((CGImage, CGFloat) -> Void)? = nil,
         onSettings: @escaping () -> Void, onEnd: @escaping () -> Void) {
        self.settings = settings
        self.onAsk = onAsk
        self.onAttach = onAttach
        self.onSettings = onSettings
        self.onEnd = onEnd
        readText = { try await settings.textReader.ready(.shared).read($0) }
        let active = NSScreen.underPointer
        for capture in captures {
            let model = EditorModel(capture: capture)
            model.isAttaching = onAttach != nil
            model.isAsking = (settings.showsAsk || asking) && !model.isAttaching
            model.asksFirst = model.isAsking
            model.askToggled = { [weak self, weak model] on in
                self?.settings.showsAsk = on
                self?.panels.filter { $0.model !== model }.forEach { $0.model.isAsking = on }
            }
            model.privacyChanged = { [weak self, weak model] value in
                self?.panels.filter { $0.model !== model }.forEach { $0.model.privateChat = value }
            }
            let panel = OverlayPanel(model: model, settings: settings)
            model.commit = { [weak panel] in panel?.canvas.commitText() }
            model.perform = { [weak self, weak model, weak panel] action in
                guard let self, let model, let panel else { return }
                perform(action, model: model, panel: panel)
            }
            model.activated = { [weak self, weak model] in
                // Only one display has a region at a time.
                self?.panels.filter { $0.model !== model }.forEach { $0.model.region = nil }
            }
            if wholeScreen, capture.screen == active { model.region = model.bounds }
            panels.append((model, panel))
        }
        panels.forEach { $0.panel.orderFrontRegardless() }
        let first = panels.first { $0.model.capture.screen == active } ?? panels.first
        first?.panel.makeKey()
        first.map { _ = $0.panel.makeFirstResponder($0.panel.canvas) }
        NSCursor.crosshair.set()
        if reuseRegion { restoreRegion() }
    }

    private func restoreRegion() {
        guard let last = settings.lastRegion, let target = panels.first(where: { last.matches($0.model) }) else {
            NSSound.beep()
            return
        }
        target.model.activated()
        target.model.region = last.rect
        target.panel.makeKey()
        target.panel.makeFirstResponder(target.panel.canvas)
    }

    func close() {
        guard !panels.isEmpty else { return }
        cancelExtraction?()
        cancelExtraction = nil
        panels.forEach { $0.model.forgetTranslation(); $0.panel.orderOut(nil); $0.panel.contentView = nil }
        panels.removeAll()
        NSCursor.arrow.set()
        onEnd()
    }

    /// The button shows how it goes. If it takes long, a notice in the corner goes on with it.
    private func extractText(_ image: CGImage, model: EditorModel, screen: NSScreen) {
        guard model.reading == nil, cancelExtraction == nil else { return }
        model.reading = .working
        let region = CaptureRegion(model)
        let board = board, changeCount = board.changeCount
        let read = Task { [readText] in try await readText(image) }
        let handOver = Task { [weak self, patience] in
            try await Task.sleep(for: patience)
            guard let self, !Task.isCancelled, !panels.isEmpty else { return }
            // The toast now owns the read. Closing the overlay should not cancel it.
            cancelExtraction = nil
            if let region { settings.lastRegion = region }
            close()
            Output.waitForText(read, isFirstTime: settings.textReader.ready(.shared) == .vision,
                               board: board, changeCount: changeCount, screen: screen)
        }
        let extraction = Task { [weak self] in
            // Long enough to be seen.
            async let shown: Void? = try? Task.sleep(for: .milliseconds(500))
            let result = await read.result
            _ = await shown
            guard !handOver.isCancelled, let self, !Task.isCancelled, !panels.isEmpty else { return handOver.cancel() }
            handOver.cancel()
            switch result {
            case .failure(let error):
                close()
                NSAlert(error: error).runModal()
            case .success(let text) where text.isEmpty:
                model.reading = .nothing
                try? await Task.sleep(for: .seconds(1.5))
                model.reading = nil
                cancelExtraction = nil
            case .success(let text):
                if let region { settings.lastRegion = region }
                guard Output.copyRecognized(text, to: board, ifUnchanged: changeCount, screen: screen) else { return close() }
                model.reading = .done
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                close()
                Output.showCopied(text, on: screen)
            }
        }
        cancelExtraction = {
            handOver.cancel()
            read.cancel()
            extraction.cancel()
        }
    }

    private func perform(_ action: EditorAction, model: EditorModel, panel: OverlayPanel) {
        panel.canvas.commitText()
        switch action {
        case .reuseRegion: return restoreRegion()
        case .cancel: return close()
        case .openSettings: close(); return onSettings()
        case .translate: return model.toggleTranslation(to: settings.translationLanguage)
        default: break
        }
        // The editor stays until the file is written, and pressing again must not write another.
        guard saving == nil else { return }
        guard let image = model.render() else { return NSSound.beep() }
        let scale = model.capture.scale, screen = model.capture.screen

        func finish() {
            if let region = CaptureRegion(model) { settings.lastRegion = region }
            close()
        }

        func save(copy: Bool = false) {
            saving = Task {
                defer { saving = nil }
                do {
                    let png = try await Output.save(image, scale: scale, folder: settings.saveFolder, screen: screen)
                    // Closed with Esc in the meantime: the file is there, but nothing else has to happen.
                    guard !panels.isEmpty else { return }
                    finish()
                    if copy { Output.copy(image, png: png, scale: scale, screen: screen) }
                } catch {
                    // The overlay sits above modal alerts.
                    panels.forEach { $0.panel.orderOut(nil) }
                    showSaveError(error)
                    panels.forEach { $0.panel.orderFrontRegardless() }
                    if !panels.isEmpty { panel.makeKey() }
                }
            }
        }

        switch action {
        case .cancel, .openSettings, .reuseRegion, .translate: break
        case .accept:
            if let onAttach { finish(); return onAttach(image, scale) }
            switch settings.acceptAction {
            case .copy: finish(); Output.copy(image, scale: scale, screen: screen)
            case .save: save()
            case .both: save(copy: true)
            }
        case .copy: finish(); Output.copy(image, scale: scale, screen: screen)
        case .save: save()
        case .saveAs:
            // The dialog needs the screen; bring the editor back if the user changes their mind.
            panels.forEach { $0.panel.orderOut(nil) }
            if Output.saveAs(image, scale: scale, folder: settings.saveFolder, screen: screen) {
                finish()
            } else {
                panels.forEach { $0.panel.orderFrontRegardless() }
                panel.makeKey()
            }
        case .extractText where !model.shownTranslation.isEmpty:
            // What is on the screen, without reading it again.
            let text = model.shownTranslation.map(\.text).joined(separator: "\n"), count = board.changeCount
            finish()
            if Output.copyRecognized(text, to: board, ifUnchanged: count, screen: screen) { Output.showCopied(text, isTranslation: true, on: screen) }
        case .extractText: extractText(image, model: model, screen: screen)
        case .share: finish(); Output.share(image, scale: scale, screen: screen)
        case .openInPreview: finish(); Output.openInPreview(image, scale: scale, screen: screen)
        case .pin, .ask:
            let r = model.region ?? model.bounds
            let origin = screen.frame
            finish()
            let frame = CGRect(x: origin.minX + r.minX, y: origin.maxY - r.maxY, width: r.width, height: r.height)
            if case .ask(let question) = action { onAsk(image, scale, question, frame, model.privateChat || !settings.keepHistory) }
            else { PinnedCaptures.shared.show(image, scale: scale, frame: frame, screen: screen) }
        }
    }
}
