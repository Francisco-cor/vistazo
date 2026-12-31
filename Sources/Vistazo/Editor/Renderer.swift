import AppKit
import CoreImage

/// Draws annotations. The editor and the exported image share this code, so they always match.
final class Renderer {
    let base: CGImage
    /// Pixels per point.
    let scale: CGFloat

    private let ci = CIContext()
    /// The latest of each drawing. Dragging makes one as large as the capture in every frame, so the others go.
    private var effects: [UUID: (key: EffectKey, image: CGImage)] = [:]
    var effectCount: Int { effects.count }
    private struct EffectKey: Equatable {
        var tool: Tool
        var x, y, w, h: Int
        var strength: CGFloat
    }

    init(base: CGImage, scale: CGFloat) {
        self.base = base
        self.scale = scale
    }

    /// `ctx` must use points with the origin at the top left.
    func draw(_ a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if a.isMask {
            ctx.setShouldAntialias(false)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(a.frame)
            return
        }
        ctx.setStrokeColor(a.style.color.cgColor)
        ctx.setFillColor(a.style.color.cgColor)
        ctx.setLineWidth(a.strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch a.tool {
        case .region, .move, .eyedropper:
            break
        case .pen, .highlighter:
            if a.tool == .highlighter { ctx.setAlpha(0.4) }
            ctx.addPath(Self.smooth(a.points))
            ctx.strokePath()
        case .line:
            ctx.strokeLineSegments(between: [a.start, a.end])
        case .arrow:
            drawArrow(a, in: ctx)
        case .rectangle:
            ctx.setLineJoin(.miter)
            a.style.filled ? ctx.fill(a.frame) : ctx.stroke(a.frame)
        case .ellipse:
            a.style.filled ? ctx.fillEllipse(in: a.frame) : ctx.strokeEllipse(in: a.frame)
        case .pixelate, .blur:
            drawEffect(a, in: ctx)
        case .text:
            withAppKit(ctx) { a.attributedText.draw(at: a.start) }
        case .number:
            ctx.fillEllipse(in: a.frame)
            let label = NSAttributedString(string: "\(a.number)", attributes: [
                .font: NSFont.systemFont(ofSize: a.style.badgeRadius * 1.1, weight: .bold),
                .foregroundColor: a.style.color.contrasting,
            ])
            let size = label.size()
            withAppKit(ctx) {
                label.draw(at: CGPoint(x: a.start.x - size.width / 2, y: a.start.y - size.height / 2))
            }
        }
    }

    /// Below the annotations, so what they cover stays covered.
    func draw(_ t: TranslatedText, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(t.background.cgColor)
        ctx.fill(t.box)
        let text = TranslatedText.string(t.text, size: t.fontSize, color: t.ink.nsColor)
        withAppKit(ctx) { text.draw(with: t.place, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
    }

    /// Blur and pixelation sample the original capture. Over a black box they would show again what it
    /// hides, so they always go below the drawings.
    static func inOrder(_ annotations: [Annotation]) -> [Annotation] {
        annotations.filter(\.tool.isEffect) + annotations.filter { !$0.tool.isEffect }
    }

    /// The capture cropped to `rect`, with annotations, at full resolution.
    func export(_ rect: CGRect, annotations: [Annotation], translation: [TranslatedText] = []) -> CGImage? {
        let px = pixelRect(rect)
        guard px.width >= 1, px.height >= 1, let crop = base.cropping(to: px) else { return nil }
        // Already in the colors of the file, or a 5K capture would be converted once more.
        let rgb = ImageFile.standardSpace(for: base)
        guard let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: rgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        ctx.translateBy(x: 0, y: CGFloat(crop.height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -px.minX / scale, y: -px.minY / scale)
        translation.forEach { draw($0, in: ctx) }
        Self.inOrder(annotations).forEach { draw($0, in: ctx) }
        return ctx.makeImage()
    }

    /// The color of the original capture at a point, in sRGB, whatever the profile of the display.
    func color(at p: CGPoint) -> InkColor? {
        let x = max(0, min(base.width - 1, Int(p.x * scale))), y = max(0, min(base.height - 1, Int(p.y * scale)))
        guard let dot = base.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return InkColor(red: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255, blue: CGFloat(bytes[2]) / 255)
    }

    /// Whole pixels, inside the image.
    func pixelRect(_ rect: CGRect) -> CGRect {
        let r = rect.standardized
        let x0 = (r.minX * scale).rounded(), y0 = (r.minY * scale).rounded()
        let x1 = (r.maxX * scale).rounded(), y1 = (r.maxY * scale).rounded()
        let clipped = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            .intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
        return clipped.isNull ? .zero : clipped
    }

    // MARK: - Pieces

    private func withAppKit(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawArrow(_ a: Annotation, in ctx: CGContext) {
        let length = hypot(a.end.x - a.start.x, a.end.y - a.start.y)
        guard length > 0 else { return }
        let angle = atan2(a.end.y - a.start.y, a.end.x - a.start.x)
        let head = min(8 + a.style.width * 3, length)
        let neck = CGPoint(x: a.end.x - cos(angle) * head * 0.8, y: a.end.y - sin(angle) * head * 0.8)
        ctx.strokeLineSegments(between: [a.start, neck])
        ctx.move(to: a.end)
        for side in [CGFloat(-1), 1] {
            let wing = angle + .pi + side * .pi / 7
            ctx.addLine(to: CGPoint(x: a.end.x + cos(wing) * head, y: a.end.y + sin(wing) * head))
        }
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawEffect(_ a: Annotation, in ctx: CGContext) {
        let px = pixelRect(a.frame)
        guard px.width >= 1, px.height >= 1, let image = effect(a, px, a.style.effectStrength * scale) else { return }
        let r = CGRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale)
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(origin: .zero, size: r.size))
    }

    /// Forgets those of drawings that were deleted or undone.
    func keepEffects(of shown: [Annotation]) {
        guard !effects.isEmpty else { return }
        let ids = Set(shown.map(\.id))
        effects = effects.filter { ids.contains($0.key) }
    }

    private func effect(_ a: Annotation, _ px: CGRect, _ strength: CGFloat) -> CGImage? {
        let key = EffectKey(tool: a.tool, x: Int(px.minX), y: Int(px.minY), w: Int(px.width), h: Int(px.height), strength: strength)
        if let hit = effects[a.id], hit.key == key { return hit.image }
        effects[a.id] = nil
        guard let crop = base.cropping(to: px) else { return nil }
        let input = CIImage(cgImage: crop)
        let output = a.tool == .blur
            ? input.clampedToExtent().applyingGaussianBlur(sigma: strength)
            : input.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: strength, kCIInputCenterKey: CIVector(x: 0, y: 0),
            ])
        let image = ci.createCGImage(output, from: input.extent)
        effects[a.id] = image.map { (key, $0) }
        return image
    }

    private static func smooth(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}
