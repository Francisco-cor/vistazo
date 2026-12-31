import AppKit

enum Tool: String, CaseIterable, Identifiable {
    case region, move, pen, highlighter, line, arrow, rectangle, ellipse, pixelate, blur, text, number, eyedropper
    var id: String { rawValue }

    /// Shapes fully described by a start and an end point.
    var isTwoPoint: Bool {
        switch self {
        case .line, .arrow, .rectangle, .ellipse, .pixelate, .blur: true
        default: false
        }
    }
    var isFreehand: Bool { self == .pen || self == .highlighter }
    var isEffect: Bool { self == .pixelate || self == .blur }
    var isBox: Bool { [.rectangle, .ellipse, .pixelate, .blur].contains(self) }
    var drawsAnnotation: Bool { ![.region, .move, .eyedropper].contains(self) }

    var usesColor: Bool { drawsAnnotation && self != .pixelate && self != .blur }
    var canFill: Bool { self == .rectangle || self == .ellipse }

    /// The key that chooses it.
    var key: Character {
        switch self {
        case .region: "c"
        case .move: "v"
        case .pen: "p"
        case .highlighter: "h"
        case .line: "l"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "e"
        case .pixelate: "x"
        case .blur: "b"
        case .text: "t"
        case .number: "n"
        case .eyedropper: "i"
        }
    }

    init?(key event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        var typed = event.charactersIgnoringModifiers?.lowercased().first
        // Russian, Greek, Arabic and others write Latin letters with ⌘, on the same keys.
        if typed?.isASCII != true { typed = event.characters(byApplyingModifiers: .command)?.lowercased().first }
        guard let tool = Self.allCases.first(where: { $0.key == typed }) else { return nil }
        self = tool
    }
}

struct InkColor: Equatable, Hashable {
    var red, green, blue: CGFloat
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    /// As it is written in a web page.
    var hex: String {
        let parts = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }
    /// Black or white, whichever reads better on top of this colour.
    var contrasting: NSColor {
        0.299 * red + 0.587 * green + 0.114 * blue > 0.6 ? .black : .white
    }

    static let palette: [InkColor] = [
        .init(red: 0.93, green: 0.16, blue: 0.22), .init(red: 1.00, green: 0.55, blue: 0.10),
        .init(red: 1.00, green: 0.84, blue: 0.10), .init(red: 0.20, green: 0.75, blue: 0.35),
        .init(red: 0.12, green: 0.56, blue: 1.00), .init(red: 0.62, green: 0.32, blue: 0.87),
        .init(red: 0, green: 0, blue: 0), .init(red: 1, green: 1, blue: 1),
    ]
}

struct InkStyle: Equatable {
    var color = InkColor.palette[0]
    /// 1...20. Line width, and also the strength of blur, pixelate, text and numbers.
    var width: CGFloat = 4
    var filled = false

    var fontSize: CGFloat { 10 + width * 3 }
    var badgeRadius: CGFloat { 9 + width * 1.5 }
    var effectStrength: CGFloat { 4 + width * 1.5 }
}

/// Coordinates are points of the captured display, with the origin at the top left.
struct Annotation: Identifiable, Equatable {
    var id = UUID()
    var tool: Tool
    var points: [CGPoint]
    var style: InkStyle
    var text = ""
    var number = 0
    var isMask = false

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.last ?? .zero }

    var attributedText: NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: style.fontSize, weight: .semibold),
            .foregroundColor: style.color.nsColor,
        ])
    }

    /// Geometry without the stroke width.
    var frame: CGRect {
        switch tool {
        case .text:
            return CGRect(origin: start, size: attributedText.size())
        case .number:
            let r = style.badgeRadius
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        default:
            guard let first = points.first else { return .null }
            return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
        }
    }

    /// Too small to have been drawn on purpose.
    var isNegligible: Bool {
        switch tool {
        case .text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .number: false
        case .pen, .highlighter: points.count < 2
        case .line, .arrow: hypot(end.x - start.x, end.y - start.y) < 3
        default: frame.width < 3 || frame.height < 3
        }
    }

    func contains(_ p: CGPoint, tolerance: CGFloat = 6) -> Bool {
        let reach = tolerance + (tool.isTwoPoint || tool.isFreehand ? strokeWidth / 2 : 0)
        switch tool {
        case .line, .arrow, .pen, .highlighter:
            return zip(points, points.dropFirst()).contains { Self.distance(p, $0, $1) <= reach }
        case .rectangle where !style.filled:
            return frame.insetBy(dx: -reach, dy: -reach).contains(p)
                && !frame.insetBy(dx: reach, dy: reach).contains(p)
        case .ellipse:
            func inside(_ r: CGRect) -> Bool {
                guard r.width > 0, r.height > 0, !r.isNull else { return false }
                let x = (p.x - r.midX) / (r.width / 2), y = (p.y - r.midY) / (r.height / 2)
                return x * x + y * y <= 1
            }
            return inside(frame.insetBy(dx: -reach, dy: -reach))
                && (style.filled || !inside(frame.insetBy(dx: reach, dy: reach)))
        default:
            return frame.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    var strokeWidth: CGFloat { tool == .highlighter ? style.width * 4 : style.width }

    mutating func translate(by d: CGSize) {
        points = points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
    }

    /// Resize grips: the two ends of a line, or the four corners of a box.
    var grips: [CGPoint] {
        guard tool.isTwoPoint, points.count == 2 else { return [] }
        if !tool.isBox { return points }
        return [start, end, CGPoint(x: start.x, y: end.y), CGPoint(x: end.x, y: start.y)]
    }

    mutating func moveGrip(_ index: Int, to p: CGPoint) {
        switch index {
        case 0: points[0] = p
        case 1: points[1] = p
        case 2: points[0].x = p.x; points[1].y = p.y
        case 3: points[1].x = p.x; points[0].y = p.y
        default: break
        }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
        let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

/// The list of annotations plus undo and redo.
struct AnnotationDocument {
    private(set) var annotations: [Annotation] = []
    private var past: [[Annotation]] = []
    private var future: [[Annotation]] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var nextNumber: Int { (annotations.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1 }

    subscript(id: UUID) -> Annotation? { annotations.first { $0.id == id } }

    func topmost(at p: CGPoint) -> Annotation? { Renderer.inOrder(annotations).last { $0.contains(p) } }

    /// Call once before a change, so that a whole drag is a single undo step.
    mutating func checkpoint() {
        past.append(annotations)
        future.removeAll()
    }
    mutating func add(_ a: Annotation) {
        checkpoint()
        // Blur and pixelation sample the original. Keep privacy masks above those effects.
        annotations.insert(a, at: annotations.firstIndex(where: \.isMask) ?? annotations.endIndex)
    }
    mutating func addMasks(_ masks: [Annotation]) {
        guard !masks.isEmpty else { return }
        checkpoint()
        annotations.append(contentsOf: masks)
    }
    mutating func remove(_ id: UUID) {
        guard self[id] != nil else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
    }
    /// Changes in place, without an undo step of its own.
    mutating func replace(_ a: Annotation) {
        guard let i = annotations.firstIndex(where: { $0.id == a.id }) else { return }
        annotations[i] = a
    }
    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(annotations)
        annotations = previous
    }
    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(annotations)
        annotations = next
    }
}
