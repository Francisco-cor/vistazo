import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Copy, save, share and read the text of a finished capture.
@MainActor
enum Output {
    /// `png` is the file if it was already made.
    static func copy(_ image: CGImage, png: Data? = nil, scale: CGFloat, screen: NSScreen) {
        guard let png = png ?? ImageFile.png(image, scale: scale) else { return fail(screen) }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
        Toast.show("Copied to the clipboard", symbol: "doc.on.doc", image: image, on: screen)
    }

    @discardableResult
    static func save(_ image: CGImage, scale: CGFloat, folder: URL, screen: NSScreen) throws -> Data {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder.appending(path: fileName + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(fileName) (\(n)).png")
            n += 1
        }
        let png = try write(image, scale, to: url)
        Toast.show("Saved in \(folder.lastPathComponent)", symbol: "checkmark.circle", image: image, on: screen) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        return png
    }

    /// Returns false if the user cancels.
    static func saveAs(_ image: CGImage, scale: CGFloat, folder: URL, screen: NSScreen) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = fileName
        if FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try write(image, scale, to: url)
            Toast.show("Saved in \(url.deletingLastPathComponent().lastPathComponent)", symbol: "checkmark.circle", image: image, on: screen)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    static func copy(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    static func copyRecognized(_ text: String, to board: NSPasteboard, ifUnchanged changeCount: Int, screen: NSScreen) -> Bool {
        guard board.changeCount == changeCount else {
            Toast.show("Click to copy recognized text", reading: .done, on: screen, seconds: 10) {
                copy(text, to: board)
            }
            return false
        }
        copy(text, to: board)
        return true
    }

    static func showCopied(_ text: String, on screen: NSScreen) {
        Toast.show("Text copied", reading: .done, detail: text, on: screen)
    }

    /// For the first time, when macOS may still be preparing its models, and for the slower readers.
    static func waitForText(_ read: Task<String, Error>, isFirstTime: Bool, board: NSPasteboard, changeCount: Int, screen: NSScreen) {
        Toast.show("Reading the text…", reading: .working, detail: isFirstTime ? String(localized: "The first time, macOS can take a minute to get ready.") : nil,
                   on: screen, seconds: 180)
        Task {
            do {
                let text = try await read.value
                guard !text.isEmpty else { return _ = Toast.show("No text found", reading: .nothing, on: screen) }
                guard copyRecognized(text, to: board, ifUnchanged: changeCount, screen: screen) else { return }
                showCopied(text, on: screen)
            } catch {
                Toast.hide()
                NSAlert(error: error).runModal()
            }
        }
    }

    static func share(_ image: CGImage, scale: CGFloat, screen: NSScreen) {
        guard let url = temporary(image, scale) else { return fail(screen) }
        let toast = Toast.show("Share", symbol: "square.and.arrow.up", image: image, on: screen, seconds: 30)
        guard let view = toast.contentView else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    static func openInPreview(_ image: CGImage, scale: CGFloat, screen: NSScreen) {
        guard let url = temporary(image, scale) else { return fail(screen) }
        NSWorkspace.shared.open([url], withApplicationAt: URL(filePath: "/System/Applications/Preview.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    private static func fail(_ screen: NSScreen) {
        Toast.show("The image could not be prepared.", symbol: "exclamationmark.triangle", on: screen)
    }

    @discardableResult
    private static func write(_ image: CGImage, _ scale: CGFloat, to url: URL) throws -> Data {
        guard let data = ImageFile.png(image, scale: scale) else { throw AIError.badImage }
        try data.write(to: url, options: .atomic)
        return data
    }

    /// Another app may still have a shared capture open, so it is deleted a day later.
    static func removeOldTemporaries(in folder: URL = FileManager.default.temporaryDirectory, olderThan age: TimeInterval = 86400) {
        let files = FileManager.default
        for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.lastPathComponent.hasPrefix("Vistazo-") {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date.timeIntervalSinceNow < -age else { continue }
            try? files.removeItem(at: url)
        }
    }

    private static func temporary(_ image: CGImage, _ scale: CGFloat) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Vistazo-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: fileName + ".png")
        return (try? write(image, scale, to: url)) == nil ? nil : url
    }

    private static var fileName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Vistazo " + f.string(from: .now).replacingOccurrences(of: " at ", with: " ")
    }
}

/// A brief notice in the corner of the screen.
@MainActor
enum Toast {
    private static var current: NSPanel?
    private static var timer: Task<Void, Never>?

    @discardableResult
    static func show(_ title: LocalizedStringResource, symbol: String = "", reading: Reading? = nil, image: CGImage? = nil, detail: String? = nil,
                     on screen: NSScreen, seconds: Double = 2.6, action: (() -> Void)? = nil) -> NSPanel {
        current?.orderOut(nil)
        timer?.cancel()
        let view = NSHostingView(rootView: ToastView(title: title, symbol: symbol, reading: reading, image: image, detail: detail) {
            action?()
            hide()
        })
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
        let size = view.fittingSize, area = screen.visibleFrame
        panel.setFrame(CGRect(x: area.maxX - size.width - 8, y: area.minY + 8, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        current = panel
        timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { hide() }
        }
        return panel
    }

    static func hide() {
        current?.orderOut(nil)
        current = nil
    }
}

private struct ToastView: View {
    let title: LocalizedStringResource
    let symbol: String
    let reading: Reading?
    let image: CGImage?
    let detail: String?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
                    .frame(maxWidth: 72, maxHeight: 48).clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 2) {
                Label { Text(title) } icon: {
                    if let reading { ReadingIcon(state: reading) } else { Image(systemName: symbol) }
                }.font(.callout.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: 260, alignment: .leading) }
            }
        }
        .padding(12)
        .modifier(BarBackground())
        .padding(8)
        .onTapGesture(perform: action)
    }
}
