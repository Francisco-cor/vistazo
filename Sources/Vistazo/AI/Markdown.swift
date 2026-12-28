import Foundation

/// The answers of the models: GitHub's Markdown, which the system reads, and formulas in LaTeX.
/// What comes from a model may be anything, so what is not understood is shown as it is.
enum Markdown {
    indirect enum Block: Equatable {
        case paragraph([Piece])
        case heading(Int, [Piece])
        case code(language: String, String)
        case formula(String)
        case quote([Block])
        case list([Item])
        case table(Table)
        case rule
    }
    enum Piece: Equatable {
        case text(AttributedString)
        case formula(String)
    }
    struct Item: Equatable {
        enum Marker: Equatable { case bullet, number(Int), task(done: Bool) }
        var marker: Marker
        var blocks: [Block]
    }
    struct Table: Equatable {
        enum Alignment { case left, center, right }
        var columns: [Alignment]
        /// The first is the header. All have as many cells as there are columns.
        var rows: [[[Piece]]]
    }

    static func parse(_ text: String) -> [Block] {
        var reader = Reader()
        let source = reader.prepare(text)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let read = try? AttributedString(markdown: source, options: options) else { return [.paragraph([.text(AttributedString(text))])] }
        return reader.blocks(read.runs.map { run in
            Run(path: (run.presentationIntent?.components ?? []).reversed(), text: AttributedString(read[run.range]),
                style: run.inlinePresentationIntent ?? [], link: run.link, image: run.imageURL)
        }[...], depth: 0)
    }

    private struct Run {
        /// From the outermost block to the innermost.
        var path: [PresentationIntent.IntentType]
        var text: AttributedString
        var style: InlinePresentationIntent
        var link: URL?
        var image: URL?
        var string: String { String(text.characters) }
    }

    private struct Formula {
        var latex: String
        var isDisplay: Bool
        var source: String
    }

    private struct Reader {
        /// They are taken out before reading the Markdown, which would eat their backslashes, and leave a mark in their place.
        var formulas: [Formula] = []
        private static let open: Character = "\u{E000}", close: Character = "\u{E001}"

        // MARK: Before the system reads it

        private static let fence = try! NSRegularExpression(pattern: #"^[\s>]*(?:(?:[-*+]|\d+[.)])\s+)*(`{3,}|~{3,})([^`]*)$"#)

        mutating func prepare(_ text: String) -> String {
            var out: [String] = [], plain: [String] = [], fence: String?
            for line in text.replacing("\r\n", with: "\n").filter({ $0 != Self.open && $0 != Self.close }).components(separatedBy: "\n") {
                if let open = fence {
                    out.append(line)
                    let mark = line.drop { $0.isWhitespace || $0 == ">" }
                    if mark.hasPrefix(open), mark.allSatisfy({ $0 == open.first || $0.isWhitespace }) { fence = nil }
                } else if let m = Self.fence.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                    out += prepare(plain: &plain)
                    out.append(line)
                    fence = String(line[Range(m.range(at: 1), in: line)!])
                } else {
                    plain.append(line)
                }
            }
            return (out + prepare(plain: &plain)).joined(separator: "\n")
        }

        /// Code is matched first, so that nothing is touched inside it. A lone `~` is "about", not a line through the text.
        /// `$5 and $10` or `$HOME/$PATH` are not formulas.
        private static let marks = try! NSRegularExpression(pattern: [
            #"(?<!`)(`+)(?!`)(?:(?!\n\s*\n).)+?(?<!`)\1(?!`)"#,
            #"(?<!\\)\\\[((?:(?!\n\s*\n).)+?)\\\]"#,
            #"(?<!\\)\\\(((?:(?!\n\s*\n).)+?)\\\)"#,
            #"(?<!\\)\$\$((?:(?!\n\s*\n).)+?)\$\$"#,
            #"(\\begin\{([a-z]+\*?)\}(?:(?!\n\s*\n).)+?\\end\{\6\})"#,
            #"(?<![\\$\w])\$(?![\s$])((?:[^$\n\\]|\\.)*?(?<!\s))\$(?![\w$])"#,
            #"(?<![~/\\])(~)(?!~)"#,
        ].joined(separator: "|"), options: .dotMatchesLineSeparators)

        private mutating func prepare(plain: inout [String]) -> [String] {
            guard !plain.isEmpty else { return [] }
            var lines: [String] = []
            for line in plain {
                let content = line.drop { $0 == " " }, indent = line.prefix { $0 == " " }
                if content.count >= 3, content.allSatisfy({ $0 == "-" }), let last = lines.last, !last.isEmpty, !last.contains("|") {
                    // A line across, not a title.
                    lines += ["", line]
                } else if let bullet = content.first, "•◦▪‣●".contains(bullet), content.dropFirst().first?.isWhitespace == true {
                    lines.append(indent + "- " + content.dropFirst(2))
                } else if content.hasPrefix("##"), let i = content.firstIndex(where: { $0 != "#" }), content[i].isLetter || content[i] == "*" {
                    lines.append(content[..<i] + " " + content[i...])
                } else {
                    lines.append(line)
                }
            }
            plain = []
            let text = lines.joined(separator: "\n"), whole = text as NSString
            var out = "", end = 0
            for m in Self.marks.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                out += whole.substring(with: NSRange(location: end, length: m.range.location - end))
                end = NSMaxRange(m.range)
                let source = whole.substring(with: m.range)
                if m.range(at: 1).location != NSNotFound { out += source; continue }
                if m.range(at: 8).location != NSNotFound { out += "\\~"; continue }
                let group = [2, 3, 4, 5, 7].first { m.range(at: $0).location != NSNotFound }!
                let latex = whole.substring(with: m.range(at: group)).replacing(#/\n[ ]*>[ ]?/#, with: "\n")
                out += "\(Self.open)\(formulas.count)\(Self.close)"
                formulas.append(Formula(latex: latex.trimmingCharacters(in: .whitespacesAndNewlines), isDisplay: group != 3 && group != 7, source: source))
            }
            return [out + whole.substring(from: end)]
        }

        // MARK: What the system read

        /// Runs in a row that belong to the same block.
        private func groups(_ runs: ArraySlice<Run>, _ depth: Int) -> [ArraySlice<Run>] {
            var out: [ArraySlice<Run>] = [], start = runs.startIndex
            for i in runs.indices.dropFirst() where runs[i].path[at: depth]?.identity != runs[i - 1].path[at: depth]?.identity {
                out.append(runs[start..<i])
                start = i
            }
            return runs.isEmpty ? [] : out + [runs[start...]]
        }

        func blocks(_ runs: ArraySlice<Run>, depth: Int) -> [Block] {
            groups(runs, depth).flatMap { group -> [Block] in
                switch group.first!.path[at: depth]?.kind {
                case .header(let level): return [.heading(level, pieces(group).map(\.piece))]
                case .codeBlock(let language):
                    var code = restored(group.map(\.string).joined())
                    if code.hasSuffix("\n") { code.removeLast() }
                    let name = language?.split(separator: " ").first.map(String.init) ?? ""
                    return [name == "math" ? .formula(code) : .code(language: name, code)]
                case .blockQuote: return [.quote(blocks(group, depth: depth + 1))]
                case .orderedList: return [list(group, depth, isNumbered: true)]
                case .unorderedList: return [list(group, depth, isNumbered: false)]
                case .table(let columns): return [table(group, depth, columns)]
                case .thematicBreak: return [.rule]
                case .paragraph:
                    let found = paragraphs(pieces(group))
                    // Some models mark as part of the text a formula that is alone.
                    if depth == 0, found.count == 1, case .paragraph(let p)? = found.first, p.count == 1, case .formula(let latex)? = p.first { return [.formula(latex)] }
                    return found
                default:
                    return group.first!.path.isEmpty ? html(group.map(\.string).joined()) : paragraphs(pieces(group))
                }
            }
        }

        private func list(_ runs: ArraySlice<Run>, _ depth: Int, isNumbered: Bool) -> Block {
            .list(groups(runs, depth + 1).map { group in
                var item = Item(marker: .bullet, blocks: blocks(group, depth: depth + 2))
                if isNumbered, case .listItem(let n)? = group.first!.path[at: depth + 1]?.kind { item.marker = .number(n) }
                if case .paragraph(var pieces)? = item.blocks.first, case .text(var text)? = pieces.first {
                    let start = String(text.characters.prefix(4)).lowercased()
                    if start == "[ ] " || start == "[x] " {
                        text.characters.removeFirst(4)
                        pieces[0] = .text(text)
                        item.blocks[0] = .paragraph(pieces)
                        item.marker = .task(done: start == "[x] ")
                    }
                }
                return item
            })
        }

        private func table(_ runs: ArraySlice<Run>, _ depth: Int, _ columns: [PresentationIntent.TableColumn]) -> Block {
            .table(Table(columns: columns.map { $0.alignment == .right ? .right : $0.alignment == .center ? .center : .left },
                         rows: groups(runs, depth + 1).map { row in
                // Empty cells have no text, so they are not there.
                var cells = [[Piece]](repeating: [], count: columns.count)
                for cell in groups(row, depth + 2) {
                    if case .tableCell(let i)? = cell.first!.path[at: depth + 2]?.kind, cells.indices.contains(i) { cells[i] = pieces(cell).map(\.piece) }
                }
                return cells
            }))
        }

        /// A formula with its own line is a block, also in the middle of a paragraph.
        private func paragraphs(_ pieces: [(piece: Piece, isDisplay: Bool)]) -> [Block] {
            var out: [Block] = [], line: [Piece] = []
            func flush() {
                let pieces = Markdown.trimmed(line)
                if !pieces.isEmpty { out.append(.paragraph(pieces)) }
                line = []
            }
            for p in pieces {
                if p.isDisplay, case .formula(let latex) = p.piece { flush(); out.append(.formula(latex)) } else { line.append(p.piece) }
            }
            flush()
            return out
        }

        // MARK: Text inside a block

        private func pieces(_ runs: ArraySlice<Run>) -> [(piece: Piece, isDisplay: Bool)] {
            var text = AttributedString(), tags: [String] = []
            for run in runs {
                if run.style.contains(.inlineHTML) {
                    // Tags in a row come together.
                    for source in HTML.tags(run.string) {
                        guard let tag = HTML.tag(source) else { text += AttributedString(source); continue }
                        if tag.name == "br" { text += AttributedString("\n") }
                        else if !tag.isClosing { tags.append(tag.name) }
                        else if let i = tags.lastIndex(of: tag.name) { tags.remove(at: i) }
                    }
                    continue
                }
                var part = AttributedString(run.style.isDisjoint(with: [.softBreak, .lineBreak]) ? run.string : "\n")
                var style = run.style.subtracting([.softBreak, .lineBreak])
                for tag in tags {
                    switch tag {
                    case "b", "strong": style.insert(.stronglyEmphasized)
                    case "i", "em": style.insert(.emphasized)
                    case "s", "del", "strike": style.insert(.strikethrough)
                    case "code", "kbd": style.insert(.code)
                    case "u", "ins": part.underlineStyle = .single
                    case "sub": part.baselineOffset = -3; part.font = .caption
                    case "sup": part.baselineOffset = 5; part.font = .caption
                    default: break
                    }
                }
                if !style.isEmpty { part.inlinePresentationIntent = style }
                // A picture is not loaded, since asking for it would tell its server something: it is left as a link.
                if let url = run.link ?? run.image, url.isWeb { part.link = url }
                text += part
            }
            return split(text)
        }

        /// Puts the formulas back in their place.
        private func split(_ text: AttributedString) -> [(piece: Piece, isDisplay: Bool)] {
            var out: [(Piece, Bool)] = [], rest = text[text.startIndex..<text.endIndex]
            while let start = rest.characters.firstIndex(of: Self.open), let end = rest[start..<rest.endIndex].characters.firstIndex(of: Self.close),
                  let n = Int(String(rest.characters[rest.characters.index(after: start)..<end])), formulas.indices.contains(n) {
                if start > rest.startIndex { out.append((.text(AttributedString(rest[..<start])), false)) }
                out.append((.formula(formulas[n].latex), formulas[n].isDisplay))
                rest = rest[rest.characters.index(after: end)..<rest.endIndex]
            }
            if !rest.characters.isEmpty { out.append((.text(AttributedString(rest)), false)) }
            return out
        }

        private func restored(_ code: String) -> String {
            guard code.contains(Self.open) else { return code }
            return formulas.enumerated().reduce(code) { $0.replacing("\(Self.open)\($1.offset)\(Self.close)", with: $1.element.source) }
        }

        // MARK: HTML

        private func html(_ source: String) -> [Block] {
            let rows = HTML.table(source)
            if let columns = rows.map(\.count).max(), columns > 0 {
                return [.table(Table(columns: Array(repeating: .left, count: columns), rows: rows.map { row in
                    row.map { split(AttributedString(HTML.text($0))).map(\.piece) } + Array(repeating: [], count: columns - row.count)
                }))]
            }
            return paragraphs(split(AttributedString(HTML.text(source))))
        }
    }

    private static func trimmed(_ pieces: [Piece]) -> [Piece] {
        var pieces = pieces
        if case .text(var t)? = pieces.first {
            while t.characters.first?.isWhitespace == true { t.characters.removeFirst() }
            pieces[0] = .text(t)
        }
        if case .text(var t)? = pieces.last {
            while t.characters.last?.isWhitespace == true { t.characters.removeLast() }
            pieces[pieces.count - 1] = .text(t)
        }
        return pieces.filter { $0 != .text(AttributedString()) }
    }

    /// The few tags that models use for format. Any other, such as the `<String>` of a type, is text.
    private enum HTML {
        private static let known: Set = ["b", "strong", "i", "em", "s", "del", "strike", "code", "kbd", "u", "ins", "sub", "sup", "br", "p", "div", "span",
                                         "a", "center", "details", "summary", "font", "mark", "small", "table", "thead", "tbody", "tr", "td", "th", "hr", "ul", "ol", "li"]

        static func tag(_ source: String) -> (name: String, isClosing: Bool)? {
            guard let m = source.wholeMatch(of: #/<(/?)([A-Za-z][A-Za-z0-9]*)(?:\s[^<>]*)?/?>/#), known.contains(m.2.lowercased()) else { return nil }
            return (m.2.lowercased(), !m.1.isEmpty)
        }
        static func tags(_ source: String) -> [String] { source.matches(of: #/<!--.*?-->|<[^>]*>|[^<]+/#.dotMatchesNewlines()).map { String($0.output) } }
        static func text(_ source: String) -> String {
            var s = source.replacing(#/<!--.*?-->/#.dotMatchesNewlines(), with: "").replacing(#/</?[A-Za-z][^<>]*>/#) { m -> String in
                guard let tag = tag(String(m.output)) else { return String(m.output) }
                return tag.name == "br" ? "\n" : tag.name == "li" && !tag.isClosing ? "• " : ""
            }
            for (name, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] { s = s.replacing(name, with: character) }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        static func table(_ source: String) -> [[String]] {
            guard source.localizedCaseInsensitiveContains("<table") else { return [] }
            return source.matches(of: #/<tr\b[^>]*>(.*?)(?:</tr>|$)/#.ignoresCase().dotMatchesNewlines()).map { row in
                row.1.matches(of: #/<t[hd]\b[^>]*>(.*?)(?:</t[hd]>|$)/#.ignoresCase().dotMatchesNewlines()).map { String($0.1) }
            }
        }
    }
}

private extension Array {
    subscript(at i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
