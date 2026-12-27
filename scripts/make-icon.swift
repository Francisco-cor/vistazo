// Draws the app icon and writes an .iconset folder: swift make-icon.swift out.iconset
import AppKit

let out = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func icon(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    ctx.clip()
    let colors = [CGColor(srgbRed: 0.10, green: 0.45, blue: 1, alpha: 1), CGColor(srgbRed: 0.42, green: 0.20, blue: 0.86, alpha: 1)]
    ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!,
                           start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    // Region corners
    ctx.setStrokeColor(.white)
    ctx.setLineWidth(46)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let (a, b, l) = (290.0, 734.0, 120.0)
    for (x, y, dx, dy) in [(a, a, l, l), (b, a, -l, l), (a, b, l, -l), (b, b, -l, -l)] {
        ctx.move(to: CGPoint(x: x + dx, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y + dy))
        ctx.strokePath()
    }
    // Four-point spark
    ctx.setFillColor(.white)
    let c = 512.0, r = 150.0
    ctx.move(to: CGPoint(x: c, y: c + r))
    for (x, y) in [(c + r, c), (c, c - r), (c - r, c), (c, c + r)] {
        ctx.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: c, y: c))
    }
    ctx.fillPath()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try icon(size).write(to: out.appending(path: "icon_\(size)x\(size).png"))
    try icon(size * 2).write(to: out.appending(path: "icon_\(size)x\(size)@2x.png"))
}
