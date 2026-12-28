import AppKit
import SwiftUI

/// The clipboard holds several versions, and each app takes the best that it understands: documents and
/// spreadsheets get the format, and plain text boxes get the text.
extension Markdown {
    @MainActor static func copy(_ answer: String, to board: NSPasteboard = .general) {
        write(parse(answer), plain: answer, tabs: nil, to: board)
    }
    @MainActor static func copy(_ table: Table, to board: NSPasteboard = .general) {
        write([.table(table)], plain: source(table), tabs: tabs(table), to: board)
    }

    @MainActor private static func write(_ blocks: [Block], plain: String, tabs: String?, to board: NSPasteboard) {
        let html = html(blocks)
        let item = NSPasteboardItem()
        item.setString(page(html), forType: .html)
        // Without a font of its own it would arrive in Times.
        if let text = NSAttributedString(html: Data(page(html, style: "body{font:12pt Helvetica}code,pre{font-family:Menlo;font-size:11pt}").utf8), documentAttributes: nil),
           let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) { item.setData(rtf, forType: .rtf) }
        if let tabs { item.setString(tabs, forType: .tabularText) }
        item.setString(plain, forType: .string)
        board.clearContents()
        board.writeObjects([item])
    }
    private static func page(_ body: String, style: String = "") -> String {
        "<html><head><meta charset=\"utf-8\">\(style.isEmpty ? "" : "<style>\(style)</style>")</head><body>\(body)</body></html>"
    }

    // MARK: HTML

    static func html(_ blocks: [Block]) -> String { blocks.map(html).joined(separator: "\n") }

    private static func html(_ block: Block) -> String {
        switch block {
        case .paragraph(let p): return "<p>\(html(p))</p>"
        case .heading(let level, let p): return "<h\(level)>\(html(p))</h\(level)>"
        case .code(_, let code): return "<pre><code>\(escaped(code))</code></pre>"
        case .formula(let latex): return "<p>\(escaped(latex))</p>"
        case .quote(let blocks): return "<blockquote>\(html(blocks))</blockquote>"
        case .rule: return "<hr>"
        case .list(let items):
            var tag = "ul", start = ""
            if case .number(let n)? = items.first?.marker { tag = "ol"; if n != 1 { start = " start=\"\(n)\"" } }
            return "<\(tag)\(start)>" + items.map { item in
                var blocks = item.blocks[...], text = ""
                if case .task(let done) = item.marker { text = done ? "☑ " : "☐ " }
                // Its own paragraph would separate the text from the bullet.
                if case .paragraph(let p)? = blocks.first { text += html(p); blocks = blocks.dropFirst() }
                return "<li>\(text)\(html(Array(blocks)))</li>"
            }.joined() + "</\(tag)>"
        case .table(let table):
            // Documents read the style of each cell and ignore the one of the page.
            let rows = table.rows.enumerated().map { r, cells in
                "<tr>" + zip(cells, table.columns).map { cell, side in
                    let tag = r == 0 ? "th" : "td"
                    return "<\(tag) style=\"border:1px solid #bfbfbf;padding:4px 8px;text-align:\(side)\(r == 0 ? ";font-weight:bold;background-color:#f1f3f4;color:#000000" : "")\">\(html(cell))</\(tag)>"
                }.joined() + "</tr>"
            }
            return "<table style=\"border-collapse:collapse\" border=\"1\" cellspacing=\"0\">\(rows.joined())</table>"
        }
    }

    private static func html(_ pieces: [Piece]) -> String {
        pieces.map { piece in
            guard case .text(let text) = piece else {
                if case .formula(let latex) = piece { return escaped(latex) }
                return ""
            }
            return text.runs.map { run in
                var s = escaped(String(text[run.range].characters)).replacing("\n", with: "<br>")
                let style = run.inlinePresentationIntent ?? []
                if style.contains(.code) { s = "<code>\(s)</code>" }
                if style.contains(.stronglyEmphasized) { s = "<b>\(s)</b>" }
                if style.contains(.emphasized) { s = "<i>\(s)</i>" }
                if style.contains(.strikethrough) { s = "<s>\(s)</s>" }
                if run.underlineStyle != nil { s = "<u>\(s)</u>" }
                if let offset = run.baselineOffset, offset != 0 { s = offset < 0 ? "<sub>\(s)</sub>" : "<sup>\(s)</sup>" }
                if let link = run.link { s = "<a href=\"\(escaped(link.absoluteString))\">\(s)</a>" }
                return s
            }.joined()
        }.joined()
    }
    private static func escaped(_ s: String) -> String {
        s.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    // MARK: Text

    private static func text(_ cell: [Piece]) -> String {
        cell.map { piece in
            switch piece {
            case .text(let t): String(t.characters)
            case .formula(let latex): latex
            }
        }.joined().replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces)
    }
    /// For spreadsheets.
    static func tabs(_ table: Table) -> String { table.rows.map { $0.map(text).joined(separator: "\t") }.joined(separator: "\n") }
    /// As Markdown, for chats.
    static func source(_ table: Table) -> String {
        var lines = table.rows.map { "| " + $0.map { text($0).replacing("|", with: "\\|") }.joined(separator: " | ") + " |" }
        lines.insert("|" + table.columns.map { $0 == .right ? "---:" : $0 == .center ? ":---:" : "---" }.joined(separator: "|") + "|", at: min(1, lines.count))
        return lines.joined(separator: "\n")
    }
}

/// Copies something and shows for a moment that it did.
struct CopyButton: View {
    let title: LocalizedStringKey
    let action: () -> Void
    @State private var isCopied = false

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title, systemImage: isCopied ? "checkmark" : "doc.on.doc") {
            action()
            isCopied = true
        }
        .buttonStyle(.borderless)
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            isCopied = false
        }
    }
}
