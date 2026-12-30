import AppKit

/// What the editor can do with the finished capture.
enum EditorAction {
    case accept, cancel, copy, save, saveAs, extractText, pin, reuseRegion, share, openInPreview, ask(String), openSettings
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
        didSet { if region != oldValue && scan != .running { scan = .idle } }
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

    func render() -> CGImage? {
        guard scan != .running else { return nil }
        return region.flatMap { renderer.export($0, annotations: document.annotations) }
    }
}
