import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Vistazo

/// Left half red, right half blue.
private func picture(_ w: Int = 200, _ h: Int = 100) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: w / 2, y: 0, width: w - w / 2, height: h))
    return ctx.makeImage()!
}

/// Pixel with the origin at the top left.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    var data = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return data.prefix(3).map(Int.init)
}

private let green = InkStyle(color: InkColor(red: 0, green: 1, blue: 0), width: 4, filled: true)

@Suite struct RendererTests {
    @Test func cropsAtFullResolution() throws {
        let out = try #require(Renderer(base: picture(), scale: 2).export(CGRect(x: 40, y: 10, width: 20, height: 30), annotations: []))
        #expect(out.width == 40 && out.height == 60)
        #expect(pixel(out, 5, 5) == [255, 0, 0])
        #expect(pixel(out, 35, 5) == [0, 0, 255])
    }

    @Test func annotationsLandWhereTheyWereDrawn() throws {
        let box = Annotation(tool: .rectangle, points: [CGPoint(x: 10, y: 5), CGPoint(x: 20, y: 10)], style: green)
        let out = try #require(Renderer(base: picture(), scale: 2).export(CGRect(x: 5, y: 0, width: 50, height: 50), annotations: [box]))
        #expect(pixel(out, 15, 12) == [0, 255, 0])   // (12.5, 6) in points
        #expect(pixel(out, 15, 4) == [255, 0, 0])    // above it
        #expect(pixel(out, 15, 80) == [255, 0, 0])   // not mirrored to the bottom
    }

    @Test(arguments: [Tool.pixelate, .blur]) func effectsChangeOnlyTheirArea(tool: Tool) throws {
        // Off-centre, so that the red and blue edge falls inside one pixelate block.
        let a = Annotation(tool: tool, points: [CGPoint(x: 93, y: 20), CGPoint(x: 133, y: 60)], style: InkStyle(width: 8))
        let out = try #require(Renderer(base: picture(), scale: 1).export(CGRect(x: 0, y: 0, width: 200, height: 100), annotations: [a]))
        #expect(pixel(out, 99, 40) != [255, 0, 0])
        #expect(pixel(out, 99, 10) == [255, 0, 0])
        #expect(pixel(out, 99, 70) == [255, 0, 0])
    }

    /// Each size of a drag is a picture as large as the area, and they once added up to gigabytes.
    @Test(arguments: [Tool.pixelate, .blur]) func onlyTheLatestSizeOfAnEffectIsKept(tool: Tool) throws {
        let used = Renderer(base: picture(), scale: 1), all = CGRect(x: 0, y: 0, width: 200, height: 100)
        var a = Annotation(tool: tool, points: [CGPoint(x: 83, y: 20), .zero], style: InkStyle(width: 8))
        let other = Annotation(tool: tool, points: [CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 30)], style: InkStyle())
        for x in 100..<130 {
            a.points[1] = CGPoint(x: x, y: x - 40)
            _ = used.export(all, annotations: [a, other])
        }
        #expect(used.effectCount == 2)
        // The same picture as one that never saw the other sizes.
        let out = try #require(used.export(all, annotations: [a, other])), new = try #require(Renderer(base: picture(), scale: 1).export(all, annotations: [a, other]))
        #expect(ImageFile.png(out) == ImageFile.png(new))
        used.keepEffects(of: [other])
        #expect(used.effectCount == 1)
    }

    @Test func everyToolDraws() throws {
        let renderer = Renderer(base: picture(), scale: 1), all = CGRect(x: 0, y: 0, width: 200, height: 100)
        let plain = try #require(ImageFile.png(renderer.export(all, annotations: [])!))
        for tool in Tool.allCases where tool.drawsAnnotation {
            let a = Annotation(tool: tool, points: tool == .text || tool == .number ? [CGPoint(x: 90, y: 40)] : [CGPoint(x: 83, y: 20), CGPoint(x: 120, y: 70)],
                               style: InkStyle(color: green.color), text: "Hi", number: 1)
            #expect(ImageFile.png(renderer.export(all, annotations: [a])!) != plain, "\(tool)")
        }
    }

    @Test func colorsAreReadInSRGB() throws {
        let plain = Renderer(base: picture(), scale: 2)
        #expect(plain.color(at: CGPoint(x: 49.9, y: 10))?.hex == "#FF0000" && plain.color(at: CGPoint(x: 50, y: 10))?.hex == "#0000FF")
        // The edges of the display, where the pointer can be exactly at its size.
        #expect(plain.color(at: CGPoint(x: 100, y: 50))?.hex == "#0000FF" && plain.color(at: .zero)?.hex == "#FF0000")
        // The orange of a web page, as a Display P3 screen has it.
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3)), orange = CGColor(srgbRed: 1, green: 0.6, blue: 0.2, alpha: 1)
        let ctx = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(orange)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(ctx.makeImage()), bytes = try #require(image.dataProvider?.data as Data?)
        let found = try #require(Renderer(base: image, scale: 1).color(at: CGPoint(x: 4, y: 4)))
        // The numbers of the screen are others. Converting twice with 8 bits can move one unit.
        #expect(Int(bytes[0]) < 250)
        #expect(abs(found.red * 255 - 255) <= 1 && abs(found.green * 255 - 153) <= 1 && abs(found.blue * 255 - 51) <= 2, "\(found.hex)")
    }

    @Test func regionOutsideTheImageIsClipped() {
        let r = Renderer(base: picture(), scale: 1)
        #expect(r.pixelRect(CGRect(x: 150, y: 50, width: 500, height: 500)) == CGRect(x: 150, y: 50, width: 50, height: 50))
        #expect(r.export(CGRect(x: 500, y: 500, width: 10, height: 10), annotations: []) == nil)
    }

    @Test func attachmentsRespectTheLimits() throws {
        let a = try #require(ImageFile.attachment(picture(4000, 1000), maxSide: 1000))
        let image = try #require(ImageFile.load(a.data))
        #expect(image.width == 1000 && image.height == 250)
        #expect(a.mimeType == "image/png")
        let tight = try #require(ImageFile.attachment(picture(4000, 1000), maxSide: 1000, maxBytes: 2500))
        #expect(tight.data.count <= 2500)
    }
}

@Suite struct AnnotationTests {
    private func line() -> Annotation { Annotation(tool: .line, points: [.zero, CGPoint(x: 100, y: 0)], style: InkStyle()) }

    @Test func undoAndRedo() {
        var d = AnnotationDocument()
        d.add(line())
        d.checkpoint()
        var moved = d.annotations[0]
        moved.translate(by: CGSize(width: 0, height: 50))
        d.replace(moved)
        d.undo()
        #expect(d.annotations[0].start.y == 0)
        d.redo()
        #expect(d.annotations[0].start.y == 50)
        d.undo(); d.undo()
        #expect(d.annotations.isEmpty && !d.canUndo && d.canRedo)
        d.add(line())
        #expect(!d.canRedo)
    }

    @Test func numbersContinue() {
        var d = AnnotationDocument()
        for _ in 0..<3 { d.add(Annotation(tool: .number, points: [.zero], style: InkStyle(), number: d.nextNumber)) }
        #expect(d.annotations.map(\.number) == [1, 2, 3])
        d.undo()
        #expect(d.nextNumber == 3)
    }

    @Test func hitTesting() {
        #expect(line().contains(CGPoint(x: 50, y: 5)))
        #expect(!line().contains(CGPoint(x: 50, y: 30)))
        var box = Annotation(tool: .rectangle, points: [.zero, CGPoint(x: 100, y: 100)], style: InkStyle())
        #expect(!box.contains(CGPoint(x: 50, y: 50)))
        box.style.filled = true
        #expect(box.contains(CGPoint(x: 50, y: 50)))
    }

    @Test func cornersResizeTheBox() {
        var box = Annotation(tool: .rectangle, points: [.zero, CGPoint(x: 100, y: 100)], style: InkStyle())
        box.moveGrip(3, to: CGPoint(x: 150, y: 20))
        #expect(box.frame == CGRect(x: 0, y: 20, width: 150, height: 80))
    }
}

@Suite struct GeometryTests {
    @Test func whatIsAroundAnAreaCoversTheRestOnce() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        for hole in [CGRect(x: 10, y: 20, width: 30, height: 40), CGRect(x: -5, y: 70, width: 200, height: 50), bounds, CGRect(x: 200, y: 0, width: 5, height: 5)] {
            let parts = Geometry.around(hole, in: bounds), inside = hole.intersection(bounds)
            let area = { (r: CGRect) in r.isNull ? 0 : r.width * r.height }
            #expect(parts.reduce(0) { $0 + area($1) } == area(bounds) - area(inside))
            #expect(parts.allSatisfy { !$0.intersects(hole) && bounds.contains($0) })
        }
    }

    private let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let tools = CGSize(width: 500, height: 50), actions = CGSize(width: 700, height: 50)

    @Test func barsGoAboveAndBelow() {
        let p = Geometry.placeBars(region: CGRect(x: 300, y: 300, width: 300, height: 200), area: area, tools: tools, actions: actions)
        #expect(p.tools.maxY == 288 && p.actions.minY == 512)
    }

    @Test func barsNeverOverlapNorLeaveTheScreen() {
        for x in stride(from: 0.0, to: 960, by: 60) {
            for y in stride(from: 0.0, to: 760, by: 20) {
                for size in [CGSize(width: 40, height: 40), CGSize(width: 400, height: 300), CGSize(width: 1000, height: 800)] {
                    let region = CGRect(origin: CGPoint(x: x, y: y), size: size).intersection(area)
                    let p = Geometry.placeBars(region: region, area: area, tools: tools, actions: actions)
                    #expect(!p.tools.intersects(p.actions), "\(region)")
                    #expect(area.contains(p.tools) && area.contains(p.actions), "\(region)")
                }
            }
        }
    }

    @Test func resizingPastTheOtherSideFlips() {
        let r = RegionGrip.left.resize(CGRect(x: 100, y: 100, width: 50, height: 50), to: CGPoint(x: 200, y: 0))
        #expect(r == CGRect(x: 150, y: 100, width: 50, height: 50))
    }
}

@Suite struct SensitiveTextTests {
    @Test func recognizesCommonFormats() {
        for line in ["Contact: ana+demo@example.com", "Tel. +52 (81) 1234-5678", "4111 1111 1111 1111",
                     "Contraseña: ejemplo", "API_KEY = demo", "Bearer exampleToken", "DE89 3704 0044 0532 0130 00", "Tel. 612 345 678", "123-45-6789"] {
            #expect(SensitiveText.matches(line), "\(line)")
        }
        for line in ["Invoice 2026-118", "Total: $125", "Reset your password", "Today at 10:45"] {
            #expect(!SensitiveText.matches(line), "\(line)")
        }
    }

    /// The README says to cover secrets with one of these, so an effect added later must not undo it.
    @Test(arguments: [Tool.pixelate, .blur]) func effectsDoNotUncoverABoxDrawnByHand(tool: Tool) throws {
        let black = InkStyle(color: InkColor(red: 0, green: 0, blue: 0), filled: true)
        var document = AnnotationDocument()
        document.add(Annotation(tool: .rectangle, points: [CGPoint(x: 20, y: 10), CGPoint(x: 80, y: 40)], style: black))
        document.add(Annotation(tool: tool, points: [CGPoint(x: 5, y: 5), CGPoint(x: 95, y: 45)], style: InkStyle()))
        let out = try #require(Renderer(base: picture(), scale: 2).export(CGRect(x: 0, y: 0, width: 100, height: 50), annotations: document.annotations))
        for x in stride(from: 42, to: 158, by: 5) { for y in stride(from: 22, to: 78, by: 5) { #expect(pixel(out, x, y) == [0, 0, 0]) } }
    }

    @Test func linesOfAParagraphAreTranslatedTogether() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 20) -> CaptureTranslation.Line { .init(text: text, frame: CGRect(x: x, y: y, width: w, height: h)) }
        let found = CaptureTranslation.paragraphs([
            line("A long sentence that goes on", 10, 0, 400), line("in the next line.", 10, 26, 200), line("Another one", 10, 52, 150),
            line("Title", 10, 100, 300, 40), line("12,500.00", 500, 0, 90), line("Open", 10, 200, 50), line("Close", 10, 226, 52),
        ])
        #expect(found.map(\.text) == ["A long sentence that goes on in the next line.", "Another one", "Title", "Open", "Close"])
        #expect(found.first?.frame == CGRect(x: 10, y: 0, width: 400, height: 46) && found.first?.lineHeight == 20)
    }

    /// Whatever its length, a translation stays in the capture and does not touch what is around it.
    @Test func longTranslationsDoNotTouchTheirNeighbours() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let frames = [CGRect(x: 10, y: 10, width: 60, height: 20), CGRect(x: 150, y: 10, width: 80, height: 20), CGRect(x: 10, y: 34, width: 200, height: 44),
                      CGRect(x: 10, y: 84, width: 180, height: 20), CGRect(x: 330, y: 270, width: 66, height: 20), CGRect(x: 10, y: 200, width: 90, height: 10)]
        for words in [1, 3, 12, 60, 400] {
            let text = Array(repeating: "desconectado", count: words).joined(separator: " ")
            var done: [CGRect] = []
            for frame in frames {
                let others = frames.filter { $0 != frame }
                let fit = CaptureTranslation.fit(text, over: frame, lineHeight: min(20, frame.height), among: others + done, in: bounds)
                let box = frame.union(fit.place).insetBy(dx: -2, dy: -1)
                #expect(fit.size >= 6 && (frame.height < 20 || fit.size >= 9), "\(words) \(frame)")
                #expect(bounds.contains(box), "\(words) \(box)")
                #expect(!(others + done).contains { $0.intersects(box) }, "\(words) \(box)")
                done.append(box)
            }
        }
        // One that fits is where the original was, and one that is alone keeps its size.
        let short = CaptureTranslation.fit("Hola", over: frames[2], lineHeight: 20, among: frames, in: bounds)
        #expect(short.place == frames[2] && short.size == 16)
        let alone = CaptureTranslation.fit("Guardar los cambios", over: frames[0], lineHeight: 20, among: [frames[0]], in: bounds)
        #expect(alone.size == 16 && alone.place.minX == 10 && alone.place.width > 100)
    }

    @Test func translationGoesToALanguageThatIsNotTheOriginal() {
        let en = Locale.Language(identifier: "en"), es = Locale.Language(identifier: "es")
        #expect(CaptureTranslation.target(chosen: "", source: en, preferred: ["es-ES", "en-US"]).languageCode == "es")
        #expect(CaptureTranslation.target(chosen: "", source: es, preferred: ["es-ES", "en-US"]).languageCode == "en")
        #expect(CaptureTranslation.target(chosen: "ja", source: en, preferred: ["es-ES"]).languageCode == "ja")
        #expect(!CaptureTranslation.isSame(Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "zh-TW")))
        #expect(CaptureTranslation.isSame(Locale.Language(identifier: "es-MX"), es))
    }

    /// Otherwise a click on a visible drawing would pick the effect below it.
    @Test func aClickPicksWhatIsDrawnOnTop() {
        var document = AnnotationDocument()
        let arrow = Annotation(tool: .arrow, points: [CGPoint(x: 20, y: 50), CGPoint(x: 80, y: 50)], style: InkStyle())
        document.add(arrow)
        document.add(Annotation(tool: .pixelate, points: [.zero, CGPoint(x: 100, y: 100)], style: InkStyle()))
        #expect(document.topmost(at: CGPoint(x: 50, y: 50))?.id == arrow.id)
        #expect(document.topmost(at: CGPoint(x: 50, y: 5))?.tool == .pixelate)
    }

    @Test func opaqueMasksSurviveLaterEffectsAndPngExport() throws {
        let renderer = Renderer(base: picture(), scale: 2)
        let area = CGRect(x: 10, y: 5, width: 80, height: 40)
        let mask = try #require(SensitiveText.mask(CGRect(x: 0.25, y: 0.75, width: 0.25, height: 0.2),
                                                   crop: renderer.pixelRect(area), scale: 2))
        var document = AnnotationDocument()
        document.addMasks([mask])
        // Overlap the mask while leaving the reference pixels outside the effect.
        document.add(Annotation(tool: .blur, points: [CGPoint(x: 20, y: 5), CGPoint(x: 60, y: 20)], style: InkStyle()))
        let rendered = try #require(renderer.export(area, annotations: document.annotations))
        let png = try #require(ImageFile.png(rendered))
        let decoded = try #require(ImageFile.load(png))
        #expect(pixel(decoded, 50, 10) == [0, 0, 0])
        #expect(pixel(decoded, 50, 70) == [255, 0, 0])
        #expect(pixel(decoded, 120, 10) == [0, 0, 255])
    }
}

/// What a picture says besides its pixels.
@Suite struct ExportPrivacyTests {
    /// Names of the chunks of a PNG.
    private static func chunks(_ png: Data) -> [String] {
        let b = [UInt8](png)
        var out: [String] = [], i = 8
        while i + 8 <= b.count {
            out.append(String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self))
            i += 12 + b[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        return out
    }

    static func properties(_ data: Data) throws -> [String: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    /// A capture as it arrives from a monitor, with the profile of that monitor.
    private static func fromMonitor(_ w: Int = 200, _ h: Int = 100) throws -> CGImage {
        let space = try #require(CGColorSpace(calibratedRGBWhitePoint: [0.95, 1, 1.09], blackPoint: [0, 0, 0], gamma: [2.2, 2.2, 2.2],
                                              matrix: [0.41, 0.21, 0.02, 0.36, 0.72, 0.12, 0.18, 0.07, 0.95]))
        return try #require(picture(w, h).copy(colorSpace: space))
    }

    @Test func filesDoNotNameTheMonitor() throws {
        let png = try #require(ImageFile.png(Self.fromMonitor(), scale: 2))
        #expect(Set(Self.chunks(png)).isSubset(of: ["IHDR", "sRGB", "iCCP", "cICP", "eXIf", "pHYs", "IDAT", "IEND"]))
        let about = try Self.properties(png)
        #expect((about["ProfileName"] as? String)?.hasPrefix("sRGB") == true)
        #expect((about["DPIWidth"] as? Double).map { abs($0 - 144) < 1 } == true)
        // Only the size and the color space, no date, device, place or author.
        let exif = about["{Exif}"] as? [String: Any] ?? [:]
        #expect(Set(exif.keys).isSubset(of: ["PixelXDimension", "PixelYDimension", "ColorSpace"]))
        #expect(about["{GPS}"] == nil && about["{IPTC}"] == nil)

        // Noise does not fit as PNG, so it goes to the model as JPEG.
        let size = 300
        var noise = SystemRandomNumberGenerator()
        var bytes = (0..<(size * size * 4)).map { $0 % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &noise) }
        let space = try #require(Self.fromMonitor().colorSpace)
        let image = try #require(CGContext(data: &bytes, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let jpeg = try #require(ImageFile.attachment(image, maxBytes: 200_000))
        #expect(jpeg.mimeType == "image/jpeg")
        #expect((try Self.properties(jpeg.data)["ProfileName"] as? String)?.hasPrefix("sRGB") == true)
    }

    /// With the name of a monitor in its profile, as macOS gives them. Not from sRGB, which macOS recognizes.
    private static func namedByMonitor() throws -> CGImage {
        let original = try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998)?.copyICCData()) as Data
        var profile = original
        // The same length, so the rest of the profile stays in its place.
        for encoding in [String.Encoding.ascii, .utf16BigEndian] {
            let old = try #require("Adobe".data(using: encoding)), new = try #require("ACME1".data(using: encoding))
            while let place = profile.range(of: old, in: 128..<profile.count) { profile.replaceSubrange(place, with: new) }
        }
        // Another red too, so that no macOS takes it for the standard one by its colors. The table says where it is, after 8 bytes of type.
        let entry = try #require(profile.range(of: Data("rXYZ".utf8), in: 128..<profile.count)).upperBound
        let place = profile[entry..<(entry + 4)].reduce(0) { $0 << 8 | Int($1) }
        profile[place + 10] ^= 0x10
        try #require(profile != original)
        let space = try #require(CGColorSpace(iccData: profile as CFData))
        return try #require(picture().copy(colorSpace: space))
    }
    private static func namesMonitor(_ file: Data) throws -> Bool {
        let profile = try #require(ImageFile.load(file)?.colorSpace?.copyICCData()) as Data
        return try [String.Encoding.ascii, .utf16BigEndian].contains { profile.range(of: try #require("ACME1".data(using: $0))) != nil }
    }

    /// Files and clipboard, also in the formats that macOS makes by itself for other apps.
    @MainActor @Test func noCopyNamesTheMonitor() throws {
        let capture = try Self.namedByMonitor()
        // Without our encoder the name would be there, or this test would prove nothing.
        let raw = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(raw, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, capture, nil)
        try #require(CGImageDestinationFinalize(writer))
        #expect(try Self.namesMonitor(raw as Data))

        let out = try #require(Renderer(base: capture, scale: 2).export(CGRect(x: 0, y: 0, width: 50, height: 30), annotations: []))
        let board = NSPasteboard(name: .init("VistazoTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally(); Toast.hide() }
        for image in [capture, out] {
            let file = try #require(ImageFile.png(image, scale: 2))
            #expect(try !Self.namesMonitor(file))
            Output.copy(image, scale: 2, to: board, screen: try #require(NSScreen.main))
            let types = try #require(board.types)
            #expect(types.contains(.png))
            for type in Set(types + [.tiff]) {
                guard let data = board.data(forType: type) else { continue }
                #expect(try !Self.namesMonitor(data), "\(type.rawValue)")
                if type == .png { #expect(Set(Self.chunks(data)).isDisjoint(with: ["tEXt", "zTXt", "iTXt", "tIME"])) }
            }
        }
    }

    @Test func wideColorsAreKept() throws {
        let p3 = try #require(picture().copy(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!))
        let png = try #require(ImageFile.png(p3))
        #expect(try Self.properties(png)["ProfileName"] as? String == "Display P3")
    }

    /// Two captures that differ only under the mask must give the same file, byte by byte.
    @Test func nothingUnderAMaskReachesTheFile() throws {
        let area = CGRect(x: 0, y: 0, width: 100, height: 50)
        let mask = Annotation(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 30)],
                              style: InkStyle(color: InkColor(red: 0, green: 0, blue: 0), filled: true), isMask: true)
        let secret = Annotation(tool: .rectangle, points: [CGPoint(x: 20, y: 15), CGPoint(x: 50, y: 25)], style: green)
        let plain = picture()
        let withSecret = try #require(Renderer(base: plain, scale: 2).export(area, annotations: [secret]))
        #expect(ImageFile.png(plain) != ImageFile.png(withSecret))
        let files = try [plain, withSecret].map { base in
            let out = try #require(Renderer(base: base, scale: 2).export(area, annotations: [mask]))
            return try #require(ImageFile.png(out, scale: 2))
        }
        #expect(files[0] == files[1])
    }
}

@MainActor @Suite struct TemporaryFileTests {
    @Test func onlyOldCapturesOfVistazoAreDeleted() throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: "tests-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let old = Date.now.addingTimeInterval(-90000)
        for (name, date) in [("Vistazo-old", old), ("Vistazo-new", .now), ("Another-old", old)] {
            let url = folder.appending(path: name)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appending(path: "a.png"))
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        Output.removeOldTemporaries(in: folder)
        #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["Another-old", "Vistazo-new"])
    }
}

/// With the real displays, so it needs the screen recording permission: VISTAZO_DISPLAYS=1 swift test --filter DisplayTests
@MainActor @Suite(.serialized) struct DisplayTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VISTAZO_DISPLAYS"] != nil))
    func everyDisplayIsCapturedAtItsOwnDensity() async throws {
        try #require(ScreenCapture.isAllowed, "Allow screen recording for this terminal")
        // The same square, in points, on every display.
        let box = CGRect(x: 301, y: 203, width: 101, height: 57)
        let windows = NSScreen.screens.map { screen in
            let w = NSWindow(contentRect: CGRect(x: screen.frame.minX + box.minX, y: screen.frame.maxY - box.maxY, width: box.width, height: box.height),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .popUpMenu
            w.hasShadow = false
            w.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
            w.orderFrontRegardless()
            return w
        }
        defer { windows.forEach { $0.close() } }
        try await Task.sleep(for: .milliseconds(700))
        let captures = try await ScreenCapture.allDisplays()
        #expect(captures.count == NSScreen.screens.count)
        func isPink(_ p: [Int]) -> Bool { p[0] > 200 && p[1] < 90 && p[2] > 200 }
        for c in captures {
            let s = c.screen.backingScaleFactor
            print("Display \(c.screen.frame) at \(s)x: \(c.image.width) × \(c.image.height) pixels")
            #expect(c.scale == s)
            #expect(c.image.width == Int(c.screen.frame.width * s) && c.image.height == Int(c.screen.frame.height * s))
            let renderer = Renderer(base: c.image, scale: c.scale)
            let inside = try #require(renderer.export(box, annotations: []))
            #expect(inside.width == Int(box.width * s) && inside.height == Int(box.height * s))
            for (x, y) in [(0, 0), (inside.width - 1, 0), (0, inside.height - 1), (inside.width - 1, inside.height - 1)] {
                #expect(isPink(pixel(inside, x, y)), "corner \(x), \(y)")
            }
            // One point more on each side is no longer the window.
            let around = try #require(renderer.export(box.insetBy(dx: -1, dy: -1), annotations: []))
            for (x, y) in [(0, 0), (around.width - 1, around.height - 1)] { #expect(!isPink(pixel(around, x, y)), "outside \(x), \(y)") }
            let png = try #require(ImageFile.png(inside, scale: s))
            let name = try #require(ExportPrivacyTests.properties(png)["ProfileName"] as? String)
            print("  profile of the display: \(c.screen.colorSpace?.localizedName ?? "none"); of the file: \(name)")
            #expect(name == "Display P3" || name.hasPrefix("sRGB"))
        }
    }
}
