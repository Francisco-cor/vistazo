import AppKit
import ScreenCaptureKit
import Vision

/// A still of one display, taken before the editor covers it.
struct DisplayCapture {
    var screen: NSScreen
    var image: CGImage
    /// Pixels per point.
    var scale: CGFloat
    /// Window frames, front to back, in the display's own top-left coordinates.
    var windows: [CGRect]
}

@MainActor
enum ScreenCapture {
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func allDisplays() async throws -> [DisplayCapture] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = windowFrames()
        // All at once: with several displays the editor opens sooner, and every still is of the same moment.
        var shots: [(screen: NSScreen, id: CGDirectDisplayID, image: Task<CGImage, Error>)] = []
        for screen in NSScreen.screens {
            guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(filter.contentRect.width * scale)
            config.height = Int(filter.contentRect.height * scale)
            config.showsCursor = false
            config.captureResolution = .best
            shots.append((screen, id, Task { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }))
        }
        var out: [DisplayCapture] = []
        for (screen, id, shot) in shots {
            let image = try await shot.value
            out.append(DisplayCapture(
                screen: screen, image: image, scale: CGFloat(image.width) / screen.frame.width,
                windows: local(windows, to: CGDisplayBounds(id))
            ))
        }
        return out
    }

    /// From the points that all the displays share, whatever their density, to those of one of them.
    static func local(_ windows: [CGRect], to display: CGRect) -> [CGRect] {
        windows.map { $0.offsetBy(dx: -display.minX, dy: -display.minY) }
    }

    private static func windowFrames() -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { w in
            guard w[kCGWindowLayer] as? Int == 0, (w[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let bounds = w[kCGWindowBounds] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bounds), r.width > 40, r.height > 40 else { return nil }
            return r
        }
    }
}

/// What macOS brings to read text.
enum TextRecognition {
    @MainActor private static var preparation: Task<Void, Never>?

    /// The first time that an app reads text, macOS prepares its models for it, which took 50 seconds
    /// on an M1. Later it takes a tenth of a second, also after updating the app, but its cache is
    /// kept per version of macOS. So Vistazo reads something when it opens, before anybody waits.
    @MainActor static func prepare() {
        guard preparation == nil else { return }
        preparation = Task.detached(priority: .utility) {
            // Without text in the picture, only half of the models would be prepared.
            let sample = NSImage(size: CGSize(width: 400, height: 80), flipped: false) { box in
                NSColor.white.setFill()
                box.fill()
                ("Vistazo 123" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
                return true
            }
            guard let image = sample.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            _ = try? await recognize(image)
        }
    }

    static func read(_ image: CGImage) async throws -> String {
        await preparation?.value
        return try await recognize(image)
    }

    private static func recognize(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    static var underPointer: NSScreen? {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main
    }
}
