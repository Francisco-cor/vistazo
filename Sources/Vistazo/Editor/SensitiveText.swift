import Vision

/// Vision runs on the rendered crop. Only matching line locations leave the worker.
enum SensitiveText {
    private static let patterns = [
        // Email addresses, allowing for spacing introduced by OCR.
        #"[^\s@]+\s*@\s*[^\s@]+\s*\.\s*[a-z]{2,}"#,
        // Phone numbers, cards and long numeric identifiers. A phone number in Spain has 9 digits.
        #"(?<!\d)(?:\d[\s().\-]*){8,}\d"#,
        #"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]){11,30}\b"#,
        // Credentials with a label, or common key prefixes.
        #"\b(?:password|passwd|contraseña|contrasena|clave|api[_ -]?key|access[_ -]?token|token|secret|authorization)\s*[:=]\s*\S+"#,
        #"\b(?:bearer\s+|sk-|ghp_|github_pat_|AIza)[a-z0-9_.\-]{8,}"#
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    static func matches(_ line: String) -> Bool {
        let range = NSRange(line.startIndex..., in: line)
        return patterns.contains { $0.firstMatch(in: line, range: range) != nil }
    }

    static func detect(_ image: CGImage) async throws -> [CGRect] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US", "es-ES"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { observation in
                guard observation.topCandidates(2).contains(where: { matches($0.string) }) else { return nil }
                return observation.boundingBox
            }
        }.value
    }

    /// Vision uses a lower-left origin. Round outwards and pad the whole line in pixels.
    static func mask(_ box: CGRect, crop: CGRect, scale: CGFloat) -> Annotation? {
        let px = CGRect(x: crop.minX + box.minX * crop.width, y: crop.minY + (1 - box.maxY) * crop.height,
                        width: box.width * crop.width, height: box.height * crop.height)
        let pad = max(3, px.height * 0.15)
        let r = px.insetBy(dx: -pad, dy: -pad).integral.intersection(crop)
        guard !r.isEmpty else { return nil }
        return Annotation(tool: .rectangle, points: [CGPoint(x: r.minX / scale, y: r.minY / scale),
                                                     CGPoint(x: r.maxX / scale, y: r.maxY / scale)],
                          style: InkStyle(color: InkColor(red: 0, green: 0, blue: 0), filled: true), isMask: true)
    }
}
