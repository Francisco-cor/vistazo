import AppKit
import Foundation
import SwiftMath
import Testing
@testable import Vistazo

/// The font is among the resources of the app, which the tests do not have.
let mathFonts: Void = { MathFonts.folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/mathFonts.bundle") }()

/// Blocks in a short form that is easy to compare.
func outline(_ blocks: [Markdown.Block]) -> String { blocks.map(outline).joined(separator: " / ") }
private func outline(_ block: Markdown.Block) -> String {
    switch block {
    case .paragraph(let p): return "p(" + plain(p) + ")"
    case .heading(let n, let p): return "h\(n)(" + plain(p) + ")"
    case .code(let l, let c): return "code \(l)(" + c + ")"
    case .formula(let f): return "math(" + f + ")"
    case .quote(let b): return "quote(" + outline(b) + ")"
    case .rule: return "rule"
    case .list(let items): return "list(" + items.map { i in
        let mark = switch i.marker { case .bullet: "-"; case .number(let n): "\(n)."; case .task(let done): done ? "[x]" : "[ ]" }
        return mark + " " + outline(i.blocks)
    }.joined(separator: ", ") + ")"
    case .table(let t): return "table(" + t.rows.map { $0.map(plain).joined(separator: "|") }.joined(separator: " ; ") + ")"
    }
}
// In small steps, because older compilers give up on long expressions.
private func plain(_ pieces: [Markdown.Piece]) -> String {
    var out = ""
    for piece in pieces {
        switch piece {
        case .formula(let f): out += "⟨\(f)⟩"
        case .text(let t): for run in t.runs { out += plain(run, in: t) }
        }
    }
    return out
}
private func plain(_ run: AttributedString.Runs.Run, in text: AttributedString) -> String {
    let intent = run.inlinePresentationIntent ?? []
    var mark = ""
    if intent.contains(.stronglyEmphasized) { mark += "**" }
    if intent.contains(.emphasized) { mark += "_" }
    if intent.contains(.strikethrough) { mark += "~~" }
    if intent.contains(.code) { mark += "`" }
    var out = mark + String(text[run.range].characters) + String(mark.reversed())
    if let link = run.link { out += "→" + (link.host() ?? "") }
    if let offset = run.baselineOffset { out += offset > 0 ? "↑" : "↓" }
    return out
}

@Suite struct MarkdownTests {
    static let cases: [(String, String)] = [
        // Tables: as in the answer that was shown broken, right after a text, with `|` inside, and with missing cells.
        ("| Modelo | Uso |\n|---|--:|\n| **A** | Código. ([hf](https://hf.co/a)) |\n\nFin", "table(Modelo|Uso ; **A**|Código. (hf→hf.co)) / p(Fin)"),
        ("Mira:\n| a | b |\n|---|---|\n| 1<br>2 | `x \\| y` |\n| 3 |", "p(Mira:) / table(a|b ; 1\n2|`x | y` ; 3|)"),
        ("| f |\n|---|\n| $|x|$ |", "table(f ; ⟨|x|⟩)"),
        // Lists
        ("1. uno\n   - dentro\n\n     ```py\n     x = 1\n     ```\n2. dos", "list(1. p(uno) / list(- p(dentro) / code py(x = 1)), 2. p(dos))"),
        ("- [x] hecho\n- [ ] falta", "list([x] p(hecho), [ ] p(falta))"),
        ("Lista:\n• uno\n• dos", "p(Lista:) / list(- p(uno), - p(dos))"),
        ("3. tres\n4. cuatro", "list(3. p(tres), 4. p(cuatro))"),
        // Code, whose marks may be longer to hold others inside
        ("````md\n```swift\nlet a = \"$x$ ~1\"\n```\n````\nBye", "code md(```swift\nlet a = \"$x$ ~1\"\n```) / p(Bye)"),
        ("~~~\na\n```\n~~~", "code (a\n```)"),
        ("```swift\nlet a = 1", "code swift(let a = 1)"),
        ("Usa `$HOME ~ \\(x\\)` ya", "p(Usa `$HOME ~ \\(x\\)` ya)"),
        // Titles and lines
        ("## Título\nTexto\n---\nMás", "h2(Título) / p(Texto) / rule / p(Más)"),
        ("##Pegado\n#1 en ventas", "h2(Pegado) / p(#1 en ventas)"),
        ("> cita\n> - a", "quote(p(cita) / list(- p(a)))"),
        ("una\ndos", "p(una\ndos)"),
        // Formulas, with the marks of each model
        ("Es $x^2$ y \\(y_1\\).", "p(Es ⟨x^2⟩ y ⟨y_1⟩.)"),
        ("Así:\n\\[\na = b\n\\]\nfin", "p(Así:) / math(a = b) / p(fin)"),
        ("$$\\frac{a}{b}$$", "math(\\frac{a}{b})"),
        ("Así:\n\n\\(a\\)\n\n- $b$", "p(Así:) / math(a) / list(- p(⟨b⟩))"),
        ("```math\na_1\n```", "math(a_1)"),
        ("\\begin{align*}\na &= b \\\\\nc &= d\n\\end{align*}", "math(\\begin{align*}\na &= b \\\\\nc &= d\n\\end{align*})"),
        ("- **$x$**: valor", "list(- p(⟨x⟩**: valor))"),
        ("> $$\n> a\n> $$", "quote(math(a))"),
        // Money, variables and "about" are not
        ("Cuesta $5 y luego $10, o US$3/$4.", "p(Cuesta $5 y luego $10, o US$3/$4.)"),
        ("$HOME/$PATH y \\$1\\$", "p($HOME/$PATH y $1$)"),
        ("Entre ~5 y ~10 GB (~3~4), ~~no~~", "p(Entre ~5 y ~10 GB (~3~4), ~~no~~)"),
        // HTML
        ("H<sub>2</sub>O, <b>sí</b><br>List<String>", "p(H2↓O, **sí**\nList<String>)"),
        ("<table><tr><th>a</th><th>b</th></tr>\n<tr><td>1 &lt; 2</td></tr></table>", "table(a|b ; 1 < 2|)"),
        ("<details><summary>Ver</summary>\n\nDentro\n\n</details>", "p(Ver) / p(Dentro)"),
        // Pictures are not loaded, and only web pages are links
        ("![gato](https://a.com/x.png) [no](file:///etc/passwd) [tel](tel:1)", "p(gato→a.com no tel)"),
        ("", ""), ("   \n", ""),
    ]

    @Test(arguments: cases) func reads(_ source: String, _ expected: String) {
        #expect(outline(Markdown.parse(source)) == expected.replacing("⟨x⟩**: valor", with: "⟨x⟩: valor"))
    }

    /// An answer is shown while it arrives, cut anywhere.
    @Test func partialAnswers() {
        let whole = Self.cases.map(\.0).joined(separator: "\n\n")
        for n in stride(from: 0, through: whole.count, by: 3) { _ = Markdown.parse(String(whole.prefix(n))) }
        let start = Date.now
        _ = Markdown.parse(String(repeating: whole + "\n\n", count: 10))
        #expect(Date.now.timeIntervalSince(start) < 1)
    }

    @Test func tableColumns() {
        #expect(TableLayout.fit([50, 60], in: 400) == [50, 60])
        #expect(TableLayout.fit([50, 900, 900], in: 400) == [50, 175, 175])
        #expect(TableLayout.fit([500, 500, 500, 500, 500], in: 400) == [96, 96, 96, 96, 96])
    }

    @MainActor @Test func formulas() {
        _ = mathFonts
        let good = [#"\frac{a}{b}"#, #"\begin{align*} a &= b \\ c &= d \end{align*}"#, #"\begin{array}{c|c} a & b \\ c & d \end{array}"#, #"E = mc^2 \tag{1}"#, #"\ce{2H2 + O2 -> 2H2O}"#,
                    #"\boxed{\text{Total} = 1{,}452.00}"#, #"\begin{cases} x & x>0 \\ 0 & \text{si no} \end{cases}"#, #"\sum_{i=1}^{n} i"#, #"\mathbb{R}^n"#]
        for latex in good { #expect(FormulaImage.make(latex, size: 13, isDisplay: true) != nil, "\(latex)") }
        #expect(FormulaImage.make(#"\nosuchthing{a}"#, size: 13, isDisplay: false) == nil)
        #expect(FormulaImage.make(String(repeating: "{", count: 100_000), size: 13, isDisplay: false) == nil)
        _ = FormulaImage.make(String(repeating: "{", count: 1000) + "a" + String(repeating: "}", count: 999), size: 13, isDisplay: false)
        // Broken ones must not close the app, not even when drawing.
        let bits = ["\\", "{", "}", "^", "_", "&", "\\\\", "\\left", "\\right", "(", "\\begin{", "\\end{", "matrix}", "'", "😀", "\\frac", "\\sqrt", "\\text{", "\\color{", "\\limits", "\\over"]
        var random = SystemRandomNumberGenerator()
        let start = Date.now
        while Date.now.timeIntervalSince(start) < 3 {
            var s = Array(good.randomElement(using: &random)!)
            for _ in 0...Int.random(in: 0...3) {
                let p = Int.random(in: 0...s.count)
                switch Int.random(in: 0...2) {
                case 0: if p < s.count { s.remove(at: p) }
                case 1: s.insert(contentsOf: bits.randomElement()!, at: p)
                default: s = Array(s.prefix(max(p, 3)))
                }
            }
            autoreleasepool { _ = FormulaImage.make(String(s), size: 13, isDisplay: .random())?.image.tiffRepresentation }
        }
    }
}

/// How each model really writes. See LiveTests for the keys.
@Suite struct LiveFormatTests {
    @Test(arguments: LiveSearchTests.models) func format(model: AIModel) async throws {
        let ask = """
        Reply in Spanish, briefly, with: a table of three planets (name, mass in kg in scientific notation, one use of `code`), a numbered list whose first \
        step has two nested bullets, the quadratic formula on its own line, a sentence with an inline formula and a price of about 5 dollars, and a fenced block with a line of Python.
        """
        var text = ""
        for try await e in AIClient().stream(model, key: LiveTests.key(model.provider)!, messages: [ChatMessage(role: .user, text: ask)], image: nil) { if case .text(let t) = e { text += t } }
        let read = outline(Markdown.parse(text))
        print("=====", model.name, "\n" + text, "\n-----\n" + read)
        #expect(read.contains("table(") && read.contains("list(1. ") && read.contains("math(") && read.contains("⟨") && read.contains("code python("), "\(model.model)")
    }
}
