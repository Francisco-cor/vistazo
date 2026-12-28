import CoreGraphics

/// Puts the pieces that were read in the order of a person, one line of text for each row.
public enum TextLayout {
    public struct Line: Equatable {
        public var text: String
        /// With the origin at the top left.
        public var box: CGRect
        public init(text: String, box: CGRect) { self.text = text; self.box = box }
    }

    public static func text(_ lines: [Line]) -> String {
        guard !lines.isEmpty else { return "" }
        let height = median(lines.map(\.box.height))
        if let columns = columns(lines, gap: height) { return columns.map(text).joined(separator: "\n") }

        let rows = rows(lines)
        // Code keeps its indentation, which only makes sense when all characters are as wide.
        let left = lines.map(\.box.minX).min()!
        let widths = lines.filter { $0.text.count >= 8 }.map { $0.box.width / CGFloat($0.text.count) }
        let width = widths.isEmpty ? 0 : median(widths)
        let isCode = widths.count >= 3 && widths.allSatisfy { abs($0 - width) < width * 0.08 }
        return rows.map { row in
            let indent = isCode ? Int(((row[0].box.minX - left) / width).rounded()) : 0
            return String(repeating: " ", count: indent) + row.enumerated().map { i, piece in
                guard i > 0 else { return piece.text }
                // The cells of a table paste as such in a spreadsheet.
                return (piece.box.minX - row[i - 1].box.maxX > height ? "\t" : " ") + piece.text
            }.joined()
        }.joined(separator: "\n")
    }

    private static func rows(_ lines: [Line]) -> [[Line]] {
        var rows: [[Line]] = []
        for line in lines.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = rows.last?.last, abs(last.box.midY - line.box.midY) < min(last.box.height, line.box.height) / 2 {
                rows[rows.count - 1].append(line)
            } else { rows.append([line]) }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    /// Two or more columns of prose, side by side with nothing that crosses the gap. A table looks the
    /// same, but its cells are short, and it is read by rows.
    private static func columns(_ lines: [Line], gap: CGFloat) -> [[Line]]? {
        var columns: [[Line]] = [], end = -CGFloat.infinity
        for line in lines.sorted(by: { $0.box.minX < $1.box.minX }) {
            if line.box.minX > end + gap { columns.append([]) }
            columns[columns.count - 1].append(line)
            end = max(end, line.box.maxX)
        }
        guard columns.count > 1, columns.allSatisfy({ $0.count >= 3 && median($0.map { CGFloat($0.text.count) }) >= 14 }) else { return nil }
        return columns
    }

    private static func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[values.count / 2] }
}
