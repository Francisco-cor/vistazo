import COnnx
import CoreGraphics
import Foundation

/// PP-OCRv6: one model finds the lines of text and another reads each of them.
public final class PaddleOCR {
    public struct Failure: LocalizedError {
        public var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let finder, reader: OpaquePointer
    /// The first class of the reader is "nothing", and after the characters comes the space.
    private let characters: [String]

    /// `folder` has find/inference.onnx, read/inference.onnx and read/inference.yml.
    public init(library: URL, folder: URL) throws {
        try Self.check(onnx_open(library.path))
        let threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        func load(_ name: String) throws -> OpaquePointer {
            var model: OpaquePointer?
            try Self.check(onnx_load(folder.appending(path: name).path, threads, &model))
            guard let model else { throw Failure("The model could not be opened.") }
            return model
        }
        finder = try load("find/inference.onnx")
        reader = try load("read/inference.onnx")
        characters = Self.characters(try String(contentsOf: folder.appending(path: "read/inference.yml"), encoding: .utf8)) + [" "]
        guard characters.count > 100 else { throw Failure("The model could not be opened.") }
    }

    public func read(_ image: CGImage) throws -> String {
        let lines = try find(image).compactMap { box -> TextLayout.Line? in
            guard let text = try read(image, box), !text.isEmpty else { return nil }
            return TextLayout.Line(text: text, box: box)
        }
        return TextLayout.text(lines)
    }

    /// The list under `character_dict` of the file that comes with the model.
    static func characters(_ yaml: String) -> [String] {
        // By bytes: an accent alone in the list would join the space before it in one `Character`.
        let lines = Array(yaml.utf8).split(separator: UInt8(ascii: "\n"))
        let mark = Array("  - ".utf8)
        guard let start = lines.firstIndex(where: { $0.suffix(15).elementsEqual("character_dict:".utf8) }) else { return [] }
        return lines[(start + 1)...].prefix { $0.starts(with: mark) }.map { line in
            let item = String(decoding: line.dropFirst(mark.count), as: UTF8.self)
            if item.count >= 2, item.hasPrefix("'"), item.hasSuffix("'") {
                return item.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            }
            if item.count >= 2, item.hasPrefix("\""), item.hasSuffix("\""),
               let text = try? JSONDecoder().decode(String.self, from: Data(item.utf8)) { return text }
            return item
        }
    }

    // MARK: Finding

    private func find(_ image: CGImage) throws -> [CGRect] {
        let longest = CGFloat(max(image.width, image.height)), shortest = CGFloat(min(image.width, image.height))
        // Small captures are enlarged, and whole screens reduced: both read worse as they are.
        var scale = min(1, 2560 / longest)
        if shortest < 320 { scale = min(320 / shortest, 2, 2560 / longest) }
        func side(_ n: Int) -> Int { max(32, Int((CGFloat(n) * scale / 32).rounded()) * 32) }
        let w = side(image.width), h = side(image.height)
        var input = try Self.pixels(image, CGRect(x: 0, y: 0, width: image.width, height: image.height), w, h, width: w,
                                    mean: (0.485, 0.456, 0.406), deviation: (0.229, 0.224, 0.225))
        let (map, shape) = try Self.run(finder, &input, [1, 3, h, w])
        guard shape.suffix(2) == [h, w] else { throw Failure("The model gave an unexpected answer.") }
        let fx = CGFloat(image.width) / CGFloat(w), fy = CGFloat(image.height) / CGFloat(h)
        return Self.regions(map, w, h).map {
            CGRect(x: $0.minX * fx, y: $0.minY * fy, width: $0.width * fx, height: $0.height * fy)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Groups of neighbouring pixels that are text. On a screen the lines are never tilted, so an
    /// upright box is enough.
    static func regions(_ map: [Float], _ w: Int, _ h: Int) -> [CGRect] {
        var seen = [Bool](repeating: false, count: w * h), stack: [Int] = [], out: [CGRect] = []
        for start in 0..<(w * h) where !seen[start] && map[start] > 0.2 {
            var x0 = w, x1 = 0, y0 = h, y1 = 0, sum: Float = 0, count = 0
            seen[start] = true
            stack.append(start)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                sum += map[i]
                count += 1
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let n = ny * w + nx
                        if !seen[n], map[n] > 0.2 { seen[n] = true; stack.append(n) }
                    }
                }
            }
            let bw = CGFloat(x1 - x0 + 1), bh = CGFloat(y1 - y0 + 1)
            guard sum / Float(count) >= 0.45, bw >= 3, bh >= 3 else { continue }
            // The model marks only the core of each line.
            let grow = bw * bh * 1.4 / (2 * (bw + bh))
            out.append(CGRect(x: CGFloat(x0), y: CGFloat(y0), width: bw, height: bh).insetBy(dx: -grow, dy: -grow))
        }
        return out
    }

    // MARK: Reading

    private func read(_ image: CGImage, _ box: CGRect) throws -> String? {
        let box = box.integral
        guard box.width >= 2, box.height >= 2 else { return nil }
        let w = min(3200, max(8, Int((48 * box.width / box.height).rounded(.up))))
        var input = try Self.pixels(image, box, w, 48, width: max(320, w), mean: (0.5, 0.5, 0.5), deviation: (0.5, 0.5, 0.5))
        let (scores, shape) = try Self.run(reader, &input, [1, 3, 48, max(320, w)])
        guard shape.count == 3, shape[2] == characters.count + 1 else { throw Failure("The model gave an unexpected answer.") }
        return Self.decode(scores, steps: shape[1], characters)
    }

    /// Each step gives one character or nothing, and repeated ones are the same character.
    static func decode(_ scores: [Float], steps: Int, _ characters: [String]) -> String? {
        let classes = characters.count + 1
        var text = "", last = 0, sum: Float = 0, count = 0
        for step in 0..<steps {
            var best = 0, score = -Float.infinity
            for c in 0..<classes where scores[step * classes + c] > score { best = c; score = scores[step * classes + c] }
            if best != 0, best != last { text += characters[best - 1]; sum += score; count += 1 }
            last = best
        }
        return count > 0 && sum / Float(count) >= 0.5 ? text.trimmingCharacters(in: .whitespaces) : nil
    }

    // MARK: Tools

    /// Part of the image as blue, green and red planes, which is what the models learned with, on the
    /// left of a tensor of the given width.
    private static func pixels(_ image: CGImage, _ box: CGRect, _ w: Int, _ h: Int, width: Int,
                               mean: (Float, Float, Float), deviation: (Float, Float, Float)) throws -> [Float] {
        guard let part = image.cropping(to: box),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure("The image could not be prepared.")
        }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var out = [Float](repeating: 0, count: 3 * h * width)
        for (plane, (byte, m, d)) in [(2, mean.0, deviation.0), (1, mean.1, deviation.1), (0, mean.2, deviation.2)].enumerated() {
            for y in 0..<h {
                for x in 0..<w { out[(plane * h + y) * width + x] = (Float(bytes[(y * w + x) * 4 + byte]) / 255 - m) / d }
            }
        }
        return out
    }

    private static func run(_ model: OpaquePointer, _ input: inout [Float], _ shape: [Int]) throws -> ([Float], [Int]) {
        var output: UnsafeMutablePointer<Float>?, sizes = [Int64](repeating: 0, count: 8), rank: Int32 = 0
        try check(onnx_run(model, &input, shape.map(Int64.init), Int32(shape.count), &output, &sizes, &rank))
        defer { free(output) }
        let result = sizes.prefix(Int(rank)).map(Int.init)
        return (Array(UnsafeBufferPointer(start: output, count: result.reduce(1, *))), result)
    }

    private static func check(_ message: UnsafePointer<CChar>?) throws {
        if let message { throw Failure(String(cString: message)) }
    }
}
