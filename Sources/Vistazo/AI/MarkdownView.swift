import SwiftMath
import SwiftUI

/// An answer with its format.
struct MarkdownView: View {
    let text: String

    /// The whole conversation is drawn again with each word that arrives.
    private final class Box { let blocks: [Markdown.Block]; init(_ b: [Markdown.Block]) { blocks = b } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 60
        return c
    }()
    /// What is on the screen is parsed again when it changes.
    static func forget() {
        cache.removeAllObjects()
        FormulaImage.forget()
    }
    static func remembers(_ text: String) -> Bool { cache.object(forKey: text as NSString) != nil }
    private var blocks: [Markdown.Block] {
        if let box = Self.cache.object(forKey: text as NSString) { return box.blocks }
        let blocks = Markdown.parse(text)
        Self.cache.setObject(Box(blocks), forKey: text as NSString)
        return blocks
    }

    var body: some View {
        BlocksView(blocks: blocks)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlocksView: View {
    let blocks: [Markdown.Block]
    var spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in BlockView(block: block).equatable() }
        }
    }
}

private struct BlockView: View, Equatable {
    let block: Markdown.Block
    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View {
        switch block {
        case .paragraph(let p): FormulaImage.text(p).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let p):
            FormulaImage.text(p, size: level < 3 ? 16 : 13).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level < 3 ? 4 : 2)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let code): CodeView(language: language, code: code)
        case .formula(let latex):
            if let f = FormulaImage.make(latex, size: 16, isDisplay: true) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Image(nsImage: f.image).accessibilityLabel(Text(verbatim: latex)).padding(.vertical, 2)
                }
                .contextMenu { Button("Copy") { copy(latex) } }
            } else {
                CodeView(language: "", code: latex)
            }
        case .quote(let blocks):
            BlocksView(blocks: blocks).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        marker(item.marker).frame(minWidth: 14, alignment: .trailing)
                        BlocksView(blocks: item.blocks, spacing: 5)
                    }
                }
            }
        case .table(let table): TableView(table: table)
        case .rule: Divider().padding(.vertical, 2)
        }
    }

    @ViewBuilder private func marker(_ m: Markdown.Item.Marker) -> some View {
        switch m {
        case .bullet: Text(verbatim: "•")
        case .number(let n): Text(verbatim: "\(n).").monospacedDigit()
        case .task(let done): Image(systemName: done ? "checkmark.square.fill" : "square").foregroundStyle(done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
    }
}

@MainActor private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct CodeView: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language)
                Spacer()
                CopyButton("Copy code") { copy(code) }.labelStyle(.iconOnly).help("Copy code")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 6)
            ScrollView(.horizontal) {
                Text(verbatim: code).font(.system(.callout, design: .monospaced)).padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 10)
            }
        }
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct TableView: View {
    let table: Markdown.Table
    @State private var width: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            grid
            CopyButton("Copy table") { Markdown.copy(table) }.font(.caption).foregroundStyle(.secondary)
                .help("Copy the table for documents and spreadsheets. In a text box it is pasted as text.")
        }
    }

    /// Apart from the grid, because older compilers give up on the whole expression.
    private func view(_ cell: [Markdown.Piece], isHeader: Bool, side: Markdown.Table.Alignment) -> some View {
        let text: TextAlignment = side == .right ? .trailing : side == .center ? .center : .leading
        let place: Alignment = side == .right ? .topTrailing : side == .center ? .top : .topLeading
        let fill = isHeader ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear)
        return FormulaImage.text(cell, size: 12).font(isHeader ? .callout.weight(.semibold) : .callout)
            .multilineTextAlignment(text)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place)
            .background(fill)
            .overlay(alignment: .top) { if !isHeader { Divider() } }
    }

    private var grid: some View {
        ScrollView(.horizontal) {
            TableLayout(columns: table.columns.count, width: width) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { row, cells in
                    ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                        view(cell, isHeader: row == 0, side: table.columns[column])
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Columns as wide as their text while they fit. Then the widest ones share what is left, and past a minimum the table scrolls.
struct TableLayout: Layout {
    let columns: Int
    let width: CGFloat
    static let least: CGFloat = 96

    struct Sizes { var columns: [CGFloat] = [], rows: [CGFloat] = [] }

    static func fit(_ ideal: [CGFloat], in width: CGFloat) -> [CGFloat] {
        guard ideal.reduce(0, +) > width else { return ideal }
        var out = ideal, left = width, wide = Array(ideal.indices)
        while true {
            let share = left / CGFloat(max(wide.count, 1))
            let narrow = wide.filter { ideal[$0] <= max(share, least) }
            if narrow.isEmpty {
                for i in wide { out[i] = max(share, least) }
                return out
            }
            left -= narrow.reduce(0) { $0 + ideal[$1] }
            wide.removeAll(where: narrow.contains)
            if wide.isEmpty { return out }
        }
    }

    func makeCache(subviews: Subviews) -> Sizes { sizes(subviews) }
    func updateCache(_ cache: inout Sizes, subviews: Subviews) { cache = sizes(subviews) }

    private func sizes(_ subviews: Subviews) -> Sizes {
        guard columns > 0 else { return Sizes() }
        var ideal = [CGFloat](repeating: 0, count: columns)
        for (i, v) in subviews.enumerated() { ideal[i % columns] = max(ideal[i % columns], ceil(v.sizeThatFits(.unspecified).width)) }
        let widths = Self.fit(ideal, in: width)
        var rows = [CGFloat](repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (i, v) in subviews.enumerated() { rows[i / columns] = max(rows[i / columns], ceil(v.sizeThatFits(.init(width: widths[i % columns], height: nil)).height)) }
        return Sizes(columns: widths, rows: rows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) -> CGSize {
        CGSize(width: cache.columns.reduce(0, +), height: cache.rows.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Sizes) {
        var y = bounds.minY
        for (r, height) in cache.rows.enumerated() {
            var x = bounds.minX
            for c in 0..<columns where r * columns + c < subviews.count {
                subviews[r * columns + c].place(at: CGPoint(x: x, y: y), proposal: .init(width: cache.columns[c], height: height))
                x += cache.columns[c]
            }
            y += height
        }
    }
}

/// Draws LaTeX. What it does not understand is left as it was written.
@MainActor enum FormulaImage {
    final class Drawn { let image: NSImage, descent: CGFloat; init(_ i: NSImage, _ d: CGFloat) { (image, descent) = (i, d) } }
    private static var cache: [String: Drawn?] = [:]
    static func forget() { cache = [:] }
    static var isEmpty: Bool { cache.isEmpty }

    /// Commands that the library lacks, as others that look alike.
    nonisolated static func adapted(_ latex: String) -> String {
        latex.replacing(#/\\(?:tag|label)\*?\{[^{}]*\}/#, with: "")
            .replacing(#/\\begin\{array\}\s*(?:\[[a-z]\])?\s*\{[^{}]*\}/#, with: "\\begin{matrix}").replacing("\\end{array}", with: "\\end{matrix}")
            .replacing(#/\\ce\{([^{}]*)\}/#) { m in "\\mathrm{" + m.1.replacing("->", with: "\\rightarrow ").replacing(#/([A-Za-z)\]])(\d+)/#) { "\($0.1)_{\($0.2)}" } + "}" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func make(_ latex: String, size: CGFloat, isDisplay: Bool) -> Drawn? {
        let key = "\(size) \(isDisplay) \(latex)"
        if let known = cache[key] { return known }
        // Each brace is a call inside another, so a very long one could use up the stack.
        guard MathFonts.folder != nil, latex.count < 2000 else { return nil }
        var drawn: Drawn?
        var math = MathImage(latex: adapted(latex), fontSize: size, textColor: .black, labelMode: isDisplay ? .display : .text, textAlignment: .left)
        // Some letters stick out of the box that is measured.
        math.contentInsets = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 2)
        if case (nil, let image?, let layout?) = math.asImage(), image.size.width > 3 {
            // As a template it takes the color of the text around it.
            image.isTemplate = true
            image.accessibilityDescription = latex
            drawn = Drawn(image, layout.descent + 1)
        }
        if cache.count > 500 { cache = [:] }
        cache[key] = .some(drawn)
        return drawn
    }

    static func text(_ pieces: [Markdown.Piece], size: CGFloat = 13) -> Text {
        pieces.reduce(Text(verbatim: "")) { text, piece in
            switch piece {
            case .text(let t): return text + Text(t)
            case .formula(let latex):
                // The font of the formulas looks smaller than the system's.
                guard let f = make(latex, size: size * 1.15, isDisplay: false) else { return text + Text(verbatim: latex).font(.system(size: size, design: .monospaced)) }
                return text + Text(Image(nsImage: f.image)).baselineOffset(-f.descent)
            }
        }
    }
}
