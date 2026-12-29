import SwiftUI

/// A picture of the conversation in large, over the blurred chat. Those not sent yet can be edited
/// with the same tools as a capture.
struct PictureViewer: View {
    let image: CGImage
    let settings: AppSettings
    /// Nil when the picture was already sent.
    var onEdit: ((CGImage) -> Void)?
    var onClose: () -> Void
    @State private var model: EditorModel?

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 12) {
                if onEdit != nil {
                    if let model {
                        CanvasHost(model: model, settings: settings)
                        ViewThatFits(in: .horizontal) {
                            ToolsBar(model: model)
                            ToolsBar(model: model, isNarrow: true)
                        }
                        HStack {
                            Button("Cancel", action: onClose)
                            Button("Done") { model.perform(.accept) }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Image")
                        .background(CloseKeys(onClose: onClose))
                    Button("Close", action: onClose)
                }
            }
            .padding(16)
            .frame(width: area.size.width, height: area.size.height)
            .background {
                ZStack { Rectangle().fill(.ultraThinMaterial); Color.black.opacity(0.35) }
                    .contentShape(Rectangle())
                    .onTapGesture { if onEdit == nil { onClose() } }
            }
            .onAppear { if onEdit != nil { model = Self.editor(image, in: area.size, onEdit: onEdit, onClose: onClose) } }
        }
    }

    /// The marks are measured in points, so the picture is edited at the size it is shown.
    static func editor(_ image: CGImage, in area: CGSize, onEdit: ((CGImage) -> Void)?, onClose: @escaping () -> Void) -> EditorModel? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let fit = min(max(200, area.width - 32) / w, max(160, area.height - 200) / h)
        let size = CGSize(width: w * fit, height: h * fit)
        let model = EditorModel(capture: DisplayCapture(screen: screen, image: image, scale: w / size.width, windows: []), size: size)
        model.region = model.bounds
        model.perform = { [weak model] action in
            switch action {
            case .accept:
                guard let model, model.scan != .running else { return }
                model.commit()
                if model.region != model.bounds || !model.document.annotations.isEmpty {
                    guard let edited = model.render() else { return NSSound.beep() }
                    onEdit?(edited)
                }
                onClose()
            case .cancel: onClose()
            default: break
            }
        }
        return model
    }
}

/// Keeps the canvas as large as possible without changing the proportions of the picture.
private struct CanvasHost: NSViewRepresentable {
    let model: EditorModel
    let settings: AppSettings

    final class Container: NSView {
        let canvas: CanvasView
        init(canvas: CanvasView) {
            self.canvas = canvas
            super.init(frame: .zero)
            addSubview(canvas)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let size = canvas.model.bounds.size
            // Room for the grips at the edges.
            let room = bounds.insetBy(dx: 6, dy: 6)
            let f = min(room.width / size.width, room.height / size.height)
            guard f > 0 else { return }
            let shown = CGSize(width: size.width * f, height: size.height * f)
            canvas.frame = CGRect(x: bounds.midX - shown.width / 2, y: bounds.midY - shown.height / 2, width: shown.width, height: shown.height)
            canvas.setBoundsSize(size)
            canvas.needsLayout = true
        }
        override func viewDidMoveToWindow() {
            // Once SwiftUI has finished with its own focus.
            DispatchQueue.main.async { [weak self] in self.map { _ = $0.window?.makeFirstResponder($0.canvas) } }
        }
    }

    func makeNSView(context: Context) -> Container {
        let canvas = CanvasView(model: model, settings: settings, isEmbedded: true)
        model.commit = { [weak canvas] in canvas?.commitText() }
        return Container(canvas: canvas)
    }
    func updateNSView(_ view: Container, context: Context) {}
}

/// Esc, space and return close a picture that is only being looked at.
private struct CloseKeys: NSViewRepresentable {
    var onClose: () -> Void

    final class Keys: NSView {
        var onClose: () -> Void = {}
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { if [53, 49, 36].contains(event.keyCode) { onClose() } else { super.keyDown(with: event) } }
        override func viewDidMoveToWindow() {
            DispatchQueue.main.async { [weak self] in self.map { _ = $0.window?.makeFirstResponder($0) } }
        }
    }
    func makeNSView(context: Context) -> Keys { Keys() }
    func updateNSView(_ view: Keys, context: Context) { view.onClose = onClose }
}
