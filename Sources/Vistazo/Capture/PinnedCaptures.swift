import AppKit
import SwiftUI

/// Keeps each rendered capture alive only while its reference window is open.
@MainActor
final class PinnedCaptures: NSObject, NSWindowDelegate {
    static let shared = PinnedCaptures()
    private(set) var windows: [NSPanel] = []

    func show(_ image: CGImage, scale: CGFloat, frame: CGRect, screen: NSScreen) {
        let area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = String(localized: "Pinned Capture")
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        let view = PinnedView(image: image, scale: scale, opacity: { [weak panel] in panel?.alphaValue = $0 },
                              copy: { [weak panel] in Output.copy(image, scale: scale, screen: panel?.screen ?? screen) })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = CGSize(width: 210, height: 110)
        let fit = min(1, area.width / frame.width, (area.height - 80) / frame.height)
        panel.setContentSize(CGSize(width: max(210, frame.width * fit), height: max(110, frame.height * fit + 36)))
        var target = panel.frame
        target.origin = CGPoint(x: frame.minX, y: frame.maxY - target.height)
        panel.setFrame(Geometry.confine(target, to: area), display: false)
        windows.append(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        windows.removeAll { $0 === notification.object as? NSPanel }
    }
}

private struct PinnedView: View {
    let image: CGImage
    let scale: CGFloat
    let opacity: (CGFloat) -> Void
    let copy: () -> Void
    @State private var amount: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            Image(decorative: image, scale: scale).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Capture")
            Divider()
            HStack {
                Image(systemName: "circle.lefthalf.filled")
                Slider(value: $amount, in: 0.2...1) { Text("Opacity") }
                    .labelsHidden().help("Opacity").onChange(of: amount) { opacity(amount) }
                Text(amount, format: .percent.precision(.fractionLength(0))).monospacedDigit().font(.caption)
                Button("Copy", systemImage: "doc.on.doc", action: copy)
                    .labelStyle(.iconOnly).help("Copy").keyboardShortcut("c")
            }.padding(.horizontal, 10).frame(height: 35)
        }
    }
}
