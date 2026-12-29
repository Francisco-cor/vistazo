import AppKit
import Testing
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

    @Test func everyToolDraws() throws {
        let renderer = Renderer(base: picture(), scale: 1), all = CGRect(x: 0, y: 0, width: 200, height: 100)
        let plain = try #require(ImageFile.png(renderer.export(all, annotations: [])!))
        for tool in Tool.allCases where tool.drawsAnnotation {
            let a = Annotation(tool: tool, points: tool == .text || tool == .number ? [CGPoint(x: 90, y: 40)] : [CGPoint(x: 83, y: 20), CGPoint(x: 120, y: 70)],
                               style: InkStyle(color: green.color), text: "Hi", number: 1)
            #expect(ImageFile.png(renderer.export(all, annotations: [a])!) != plain, "\(tool)")
        }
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
                     "Contraseña: ejemplo", "API_KEY = demo", "Bearer exampleToken", "DE89 3704 0044 0532 0130 00"] {
            #expect(SensitiveText.matches(line), "\(line)")
        }
        for line in ["Invoice 2026-118", "Total: $125", "Reset your password", "Today at 10:45"] {
            #expect(!SensitiveText.matches(line), "\(line)")
        }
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
