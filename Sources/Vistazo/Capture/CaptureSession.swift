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

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            return canvas.escape()
        }
        // Delete and the arrows have nothing to do in an empty question.
        if event.type == .keyDown, [51, 117, 123, 124, 125, 126].contains(event.keyCode), canvas.isAwaitingQuestion { return canvas.keyDown(with: event) }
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

/// One capture, from the frozen screen to whatever the user does with it.
@MainActor
final class CaptureSession {
    private let settings: AppSettings
    private let onAsk: (CGImage, CGFloat, String, CGRect) -> Void
    private let onAttach: ((CGImage, CGFloat) -> Void)?
    private let onSettings: () -> Void
    private let onEnd: () -> Void
    private var panels: [(model: EditorModel, panel: OverlayPanel)] = []
    private var cancelExtraction: (() -> Void)?
    var showSaveError: (Error) -> Void = { NSAlert(error: $0).runModal() }
    /// The tests change these.
    var readText: (CGImage) async throws -> String
    var board = NSPasteboard.general
    /// How long the screen stays frozen while the text is being read.
    var patience = Duration.seconds(3)

    /// `asking` opens the question box this time, however the user left it.
    init(captures: [DisplayCapture], wholeScreen: Bool, asking: Bool = false, settings: AppSettings,
         onAsk: @escaping (CGImage, CGFloat, String, CGRect) -> Void, onAttach: ((CGImage, CGFloat) -> Void)? = nil,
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
    }

    func close() {
        guard !panels.isEmpty else { return }
        cancelExtraction?()
        cancelExtraction = nil
        panels.forEach { $0.panel.orderOut(nil); $0.panel.contentView = nil }
        panels.removeAll()
        NSCursor.arrow.set()
        onEnd()
    }

    /// The button shows how it goes. If it takes long, a notice in the corner goes on with it.
    private func extractText(_ image: CGImage, model: EditorModel, screen: NSScreen) {
        guard model.reading == nil, cancelExtraction == nil else { return }
        model.reading = .working
        let board = board, changeCount = board.changeCount
        let read = Task { [readText] in try await readText(image) }
        let handOver = Task { [weak self, patience] in
            try await Task.sleep(for: patience)
            guard let self, !Task.isCancelled, !panels.isEmpty else { return }
            // The toast now owns the read. Closing the overlay should not cancel it.
            cancelExtraction = nil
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
        case .cancel: return close()
        case .openSettings: close(); return onSettings()
        default: break
        }
        guard let image = model.render() else { return NSSound.beep() }
        let scale = model.capture.scale, screen = model.capture.screen

        func save(copy: Bool = false) {
            do {
                try Output.save(image, scale: scale, folder: settings.saveFolder, screen: screen)
                close()
                if copy { Output.copy(image, scale: scale, screen: screen) }
            } catch {
                // The overlay sits above modal alerts.
                panels.forEach { $0.panel.orderOut(nil) }
                showSaveError(error)
                panels.forEach { $0.panel.orderFrontRegardless() }
                panel.makeKey()
            }
        }

        switch action {
        case .cancel, .openSettings: break
        case .accept:
            if let onAttach { close(); return onAttach(image, scale) }
            switch settings.acceptAction {
            case .copy: close(); Output.copy(image, scale: scale, screen: screen)
            case .save: save()
            case .both: save(copy: true)
            }
        case .copy: close(); Output.copy(image, scale: scale, screen: screen)
        case .save: save()
        case .saveAs:
            // The dialog needs the screen; bring the editor back if the user changes their mind.
            panels.forEach { $0.panel.orderOut(nil) }
            if Output.saveAs(image, scale: scale, folder: settings.saveFolder, screen: screen) {
                close()
            } else {
                panels.forEach { $0.panel.orderFrontRegardless() }
                panel.makeKey()
            }
        case .extractText: extractText(image, model: model, screen: screen)
        case .share: close(); Output.share(image, scale: scale, screen: screen)
        case .openInPreview: close(); Output.openInPreview(image, scale: scale, screen: screen)
        case .ask(let question):
            let r = model.region ?? model.bounds
            let origin = screen.frame
            close()
            onAsk(image, scale, question, CGRect(x: origin.minX + r.minX, y: origin.maxY - r.maxY, width: r.width, height: r.height))
        }
    }
}
