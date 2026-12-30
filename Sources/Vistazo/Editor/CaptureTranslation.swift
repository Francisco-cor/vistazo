import AppKit
import NaturalLanguage
import Translation
import Vision

/// A paragraph of the capture in another language, in the place of the original.
struct TranslatedText: Equatable {
    /// Points from the upper left of the display.
    var frame: CGRect
    /// How tall a line of the original was.
    var lineHeight: CGFloat
    var text: String
    var background: InkColor
    var ink: InkColor
}

/// Reads and translates on this Mac. Nothing of the capture leaves it.
enum CaptureTranslation {
    struct Line: Equatable {
        var text: String
        /// Pixels from the upper left of the picture.
        var frame: CGRect
    }
    struct Paragraph: Equatable {
        var text: String
        var frame: CGRect
        var lineHeight: CGFloat
    }
    enum Failure: Error { case needsLanguages, unknownLanguage }

    /// macOS translates without a window of its own since version 26.
    static var isAvailable: Bool { if #available(macOS 26, *) { true } else { false } }

    static func read(_ image: CGImage) async throws -> [Line] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            let w = CGFloat(image.width), h = CGFloat(image.height)
            return (request.results ?? []).compactMap { found in
                guard let text = found.topCandidates(1).first?.string else { return nil }
                let b = found.boundingBox
                return Line(text: text, frame: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
            }
        }.value
    }

    /// Joins the lines of a paragraph, because a piece of a sentence translates badly. Numbers alone stay as they are.
    static func paragraphs(_ lines: [Line]) -> [Paragraph] {
        var out: [(lines: [Line], frame: CGRect)] = []
        for line in lines where line.text.contains(where: \.isLetter) {
            let h = line.frame.height
            let place = out.lastIndex { group in
                let last = group.lines.last!
                let gap = line.frame.minY - last.frame.maxY
                return abs(last.frame.minX - line.frame.minX) < h && abs(last.frame.height - h) < h * 0.3
                    && gap > -h * 0.5 && gap < h * 0.8
                    // A short line is the end of a paragraph, or one item of a list.
                    && last.frame.width > group.frame.width * 0.75 && last.frame.width > h * 12
                    && !".!?:。！？：".contains(last.text.last ?? " ")
            }
            if let place {
                out[place].lines.append(line)
                out[place].frame = out[place].frame.union(line.frame)
            } else { out.append(([line], line.frame)) }
        }
        return out.map { group in
            Paragraph(text: group.lines.map(\.text).joined(separator: " "), frame: group.frame,
                      lineHeight: group.lines.map(\.frame.height).reduce(0, +) / CGFloat(group.lines.count))
        }
    }

    static func language(of paragraphs: [Paragraph]) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(paragraphs.map(\.text).joined(separator: "\n"))
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    static func isSame(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        a.languageCode == b.languageCode && a.script ?? Locale.Language(identifier: a.maximalIdentifier).script == b.script ?? Locale.Language(identifier: b.maximalIdentifier).script
    }

    /// The language of the user. What is already in it goes to the next one, or to English.
    static func target(chosen: String, source: Locale.Language, preferred: [String] = Locale.preferredLanguages) -> Locale.Language {
        let wanted = ([chosen].filter { !$0.isEmpty } + preferred + ["en", "es"]).map { Locale.Language(identifier: $0) }
        return wanted.first { !isSame($0, source) }!
    }

    /// Yields each paragraph as soon as it is ready.
    static func translate(_ texts: [String], from source: Locale.Language, to target: Locale.Language) -> AsyncThrowingStream<(Int, String), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard #available(macOS 26, *) else { throw Failure.needsLanguages }
                    let session = try await session(from: source, to: target)
                    let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
                    for try await r in session.translate(batch: requests) {
                        if let i = r.clientIdentifier.flatMap(Int.init) { continuation.yield((i, r.targetText)) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The fast models if the user downloaded them, or else the others.
    @available(macOS 26, *)
    private static func session(from source: Locale.Language, to target: Locale.Language) async throws -> TranslationSession {
        #if compiler(>=6.4)
        if #available(macOS 26.4, *), await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: target) == .installed {
            return TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency)
        }
        #endif
        guard await LanguageAvailability().status(from: source, to: target) == .installed else { throw Failure.needsLanguages }
        return TranslationSession(installedSource: source, target: target)
    }

    /// The color around the text, and the one that differs most from it.
    static func colors(of frame: CGRect, in image: CGImage) -> (background: InkColor, ink: InkColor) {
        let black = InkColor(red: 0, green: 0, blue: 0), white = InkColor(red: 1, green: 1, blue: 1)
        let w = 48, h = 16
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        guard let crop = image.cropping(to: frame.integral), let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (white, black) }
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.flush()
        let pixels = (0..<w * h).map { i in (0..<3).map { Int(bytes[i * 4 + $0]) } }
        let edge = pixels.indices.filter { $0 < w || $0 >= w * (h - 1) || $0 % w == 0 || $0 % w == w - 1 }.map { pixels[$0] }
        // The middle value of each channel, so that a letter that touches the edge does not count.
        let back = (0..<3).map { c in edge.map { $0[c] }.sorted()[edge.count / 2] }
        func distance(_ p: [Int]) -> Int { (0..<3).reduce(0) { $0 + abs(p[$1] - back[$1]) } }
        let far = pixels.max { distance($0) < distance($1) }!
        func color(_ p: [Int]) -> InkColor { InkColor(red: Double(p[0]) / 255, green: Double(p[1]) / 255, blue: Double(p[2]) / 255) }
        // Too similar to be read.
        if distance(far) < 150 { return (color(back), back.reduce(0, +) > 380 ? black : white) }
        return (color(back), color(far))
    }
}
