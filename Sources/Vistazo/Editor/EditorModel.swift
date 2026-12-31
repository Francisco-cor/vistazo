import AppKit

/// What the editor can do with the finished capture.
enum EditorAction {
    case accept, cancel, copy, save, saveAs, extractText, pin, reuseRegion, share, openInPreview, ask(String), openSettings, translate
}

/// State of the editor on one display.
@MainActor
final class EditorModel: ObservableObject {
    let capture: DisplayCapture
    let renderer: Renderer
    var perform: (EditorAction) -> Void = { _ in }
    /// Finishes the text being written.
    var commit: () -> Void = {}
    /// Called when the user starts working on this display.
    var activated: () -> Void = {}

    enum Scan { case idle, running, review, noMatches, failed, changed }
    @Published private(set) var scan: Scan = .idle
    @Published var region: CGRect? {
        didSet {
            guard region != oldValue else { return }
            if scan != .running { scan = .idle }
            forgetTranslation()
        }
    }
    @Published var tool: Tool = .region { didSet { if tool != .move { selectedID = nil } } }
    @Published var document = AnnotationDocument() {
        didSet { if scan != .running { scan = .idle } }
    }
    @Published var selectedID: UUID?
    @Published var isAsking = false
    /// Set while the text is being extracted, and for a moment after.
    @Published var reading: Reading?
    /// Opening the box by hand puts the cursor in it.
    var focusesQuestion = false
    /// Puts the cursor in the question as soon as there is an area. While it is empty, the keys of the
    /// editor still work; see `CanvasView.isAwaitingQuestion`.
    var asksFirst = false
    /// Called when the user opens or closes the question box.
    var askToggled: (Bool) -> Void = { _ in }
    /// The capture is for a conversation that is already open, so accepting adds it there.
    var isAttaching = false
    @Published var question = ""
    @Published var privateChat = false
    var privacyChanged: (Bool) -> Void = { _ in }
    func setPrivateChat(_ value: Bool) {
        privateChat = value
        privacyChanged(value)
    }
    /// True while a drag is in progress; the bars hide so they do not cover the work.
    @Published var isDragging = false
    @Published var style: InkStyle {
        didSet {
            Self.lastStyle = style
            guard let id = selectedID, var a = document[id], !a.isMask, a.style != style else { return }
            if !styleEditIsOpen { document.checkpoint(); styleEditIsOpen = true }
            a.style = style
            document.replace(a)
        }
    }
    /// Moving the width slider is one undo step, not one per tick.
    private var styleEditIsOpen = false
    private static var lastStyle = InkStyle()

    /// With a size, it edits a picture inside a window instead of a whole display.
    init(capture: DisplayCapture, size: CGSize? = nil) {
        self.capture = capture
        self.size = size ?? capture.screen.frame.size
        renderer = Renderer(base: capture.image, scale: capture.scale)
        style = Self.lastStyle
    }

    private let size: CGSize
    var bounds: CGRect { CGRect(origin: .zero, size: size) }

    var pixelSize: String {
        guard let region else { return "" }
        let r = renderer.pixelRect(region)
        return "\(Int(r.width))×\(Int(r.height))"
    }

    /// The tool whose options are on show.
    var styledTool: Tool? {
        if let id = selectedID { return document[id]?.isMask == true ? nil : document[id]?.tool }
        return tool.drawsAnnotation ? tool : nil
    }

    func insert(_ quick: QuickQuestion) {
        guard quick.isReady else { return }
        if !question.isEmpty && !question.hasSuffix("\n") { question += "\n" }
        question += quick.prompt
    }

    func toggleAsking() {
        focusesQuestion = !isAsking
        isAsking.toggle()
        askToggled(isAsking)
    }

    func select(_ id: UUID?) {
        selectedID = nil
        styleEditIsOpen = false
        if let id, let a = document[id] {
            if !a.isMask { style = a.style }
            selectedID = id
        }
    }

    func undo() { selectedID = nil; styleEditIsOpen = false; document.undo() }
    func redo() { selectedID = nil; styleEditIsOpen = false; document.redo() }
    func deleteSelected() {
        guard let id = selectedID else { return }
        selectedID = nil
        document.remove(id)
    }

    func hideSensitiveText(detect: @escaping (CGImage) async throws -> [CGRect] = SensitiveText.detect) {
        guard scan != .running, reading == nil else { return }
        commit()
        guard let region, let image = render() else { scan = .failed; return }
        let original = document.annotations
        let crop = renderer.pixelRect(region)
        scan = .running
        Task { [weak self] in
            do {
                let boxes = try await detect(image)
                guard let self else { return }
                guard self.region == region, document.annotations == original, !isDragging else {
                    scan = .changed
                    return
                }
                let masks = boxes.compactMap { SensitiveText.mask($0, crop: crop, scale: self.renderer.scale) }
                document.addMasks(masks)
                selectedID = nil
                scan = masks.isEmpty ? .noMatches : .review
            } catch { self?.scan = .failed }
        }
    }

    // MARK: Translation

    enum TranslationState { case idle, working, done, noText, needsLanguages, failed }
    @Published private(set) var translationState = TranslationState.idle
    @Published private(set) var translation: [TranslatedText] = []
    @Published private(set) var showsTranslation = false
    private var translating: Task<Void, Never>?
    var shownTranslation: [TranslatedText] { showsTranslation ? translation : [] }

    func forgetTranslation() {
        translating?.cancel()
        translating = nil
        if translationState != .idle { translationState = .idle }
        if !translation.isEmpty { translation = [] }
        if showsTranslation { showsTranslation = false }
    }

    /// Translates the area, and then switches between the translation and the original.
    func toggleTranslation(to chosen: String = "",
                           read: @escaping (CGImage) async throws -> [CaptureTranslation.Line] = CaptureTranslation.read,
                           translate: @escaping ([String], Locale.Language, Locale.Language) -> AsyncThrowingStream<(Int, String), Error> = CaptureTranslation.translate) {
        if translationState == .done { return showsTranslation.toggle() }
        guard translationState != .working, scan != .running else { return }
        commit()
        forgetTranslation()
        // What is covered must not be read. The user's own words are not for translating.
        guard let region, let image = renderer.export(region, annotations: document.annotations.filter { $0.tool != .text && $0.tool != .number }) else { return }
        let origin = renderer.pixelRect(region).origin, scale = renderer.scale
        func points(_ r: CGRect) -> CGRect { CGRect(x: (origin.x + r.minX) / scale, y: (origin.y + r.minY) / scale, width: r.width / scale, height: r.height / scale) }
        // Below these it would not be read.
        let covers = document.annotations.filter { $0.isMask || $0.style.filled && $0.tool.canFill }.map(\.frame)
        translationState = .working
        showsTranslation = true
        translating = Task { [weak self] in
            var end = TranslationState.done
            do {
                let lines = try await read(image), paragraphs = CaptureTranslation.paragraphs(lines)
                // Also what is not translated, like the numbers.
                let written = lines.map { points($0.frame) }
                if paragraphs.isEmpty { end = .noText } else {
                    guard let source = CaptureTranslation.language(of: paragraphs) else { throw CaptureTranslation.Failure.unknownLanguage }
                    let target = CaptureTranslation.target(chosen: chosen, source: source)
                    for try await (i, text) in translate(paragraphs.map(\.text), source, target) {
                        guard let self, !Task.isCancelled else { return }
                        guard paragraphs.indices.contains(i) else { continue }
                        let p = paragraphs[i], colors = CaptureTranslation.colors(of: p.frame, in: image)
                        let frame = points(p.frame), others = written + covers + translation.map(\.box)
                        let fit = CaptureTranslation.fit(text, over: frame, lineHeight: p.lineHeight / scale, among: others, in: region)
                        translation.append(TranslatedText(frame: frame, text: text, place: fit.place, fontSize: fit.size, background: colors.background, ink: colors.ink))
                    }
                }
            } catch CaptureTranslation.Failure.needsLanguages { end = .needsLanguages } catch { end = .failed }
            guard let self, !Task.isCancelled else { return }
            if end != .done { translation = []; showsTranslation = false }
            translationState = end
        }
    }

    func render() -> CGImage? {
        guard scan != .running else { return nil }
        return region.flatMap { renderer.export($0, annotations: document.annotations, translation: shownTranslation) }
    }
}
