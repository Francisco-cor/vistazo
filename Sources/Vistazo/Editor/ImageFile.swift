import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageFile {
    /// PNG tagged with its density, so that a Retina capture opens at its real size.
    static func png(_ image: CGImage, scale: CGFloat = 1) -> Data? {
        encode(image, type: .png, properties: [
            kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale,
        ])
    }

    static func load(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// A picture of any kind, upright and not larger than a big screen.
    static func open(_ data: Data, maxSide: Int = 5120) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ] as CFDictionary)
        }
    }

    /// Size and format that all the providers accept.
    static func attachment(_ image: CGImage, maxSide: Int = 2560, maxBytes: Int = 3_500_000) -> ImageAttachment? {
        guard let small = resized(image, maxSide: maxSide) else { return nil }
        if let data = png(small), data.count <= maxBytes { return ImageAttachment(mimeType: "image/png", data: data) }
        for quality in [0.9, 0.75, 0.5] {
            if let data = encode(small, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: quality]),
               data.count <= maxBytes { return ImageAttachment(mimeType: "image/jpeg", data: data) }
        }
        return maxSide > 640 ? attachment(image, maxSide: maxSide / 2, maxBytes: maxBytes) : nil
    }

    static func resized(_ image: CGImage, maxSide: Int) -> CGImage? {
        let side = max(image.width, image.height)
        guard side > maxSide else { return image }
        let f = CGFloat(maxSide) / CGFloat(side)
        let w = max(1, Int(CGFloat(image.width) * f)), h = max(1, Int(CGFloat(image.height) * f))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// The only way out for every picture, so nothing but pixels, size, density and a standard color space leaves.
    private static func encode(_ image: CGImage, type: UTType, properties: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let image = inStandardColors(image), let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func standardSpace(for image: CGImage) -> CGColorSpace {
        CGColorSpace(name: image.colorSpace?.isWideGamutRGB == true ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }

    /// A capture comes in the colors of its display, and that profile carries the model of the monitor.
    private static func inStandardColors(_ image: CGImage) -> CGImage? {
        let space = standardSpace(for: image)
        if let name = image.colorSpace?.name, name == space.name { return image }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}
