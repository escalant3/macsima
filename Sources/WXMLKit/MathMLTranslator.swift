// SPDX-License-Identifier: GPL-2.0-or-later
//
// The meaning of each tag follows what wxMathML.lisp prints (fixtures 01-31)
// and how wxMaxima's MathParser.cpp reads it; wxMaxima is Copyright (C)
// Andrej Vodopivec, Gunter Koenigsmann and the wxMaxima developers,
// GPL-2.0-or-later.

import Foundation

/// One translated math chunk.
public struct MathOutput: Sendable {
    /// The output label without parentheses, such as `%o3` or `%t1`.
    public var label: String?
    /// What Maxima's `checkrat` adds after the label: `/R/` for a
    /// canonical rational expression (`rat`), `/T/` for a Taylor series,
    /// `/P/` for a Poisson series; nil for none.
    public var labelAnnotation: String? = nil
    /// Standard MathML (`<math>…</math>`), or empty when the chunk held only an image.
    public var mathML: String
    /// `mathML` with a `data-p` attribute on the element each node of
    /// `tree` became, for the renderer to measure (MathTree).
    public var taggedMathML: String = ""
    /// The parsed XML, numbered; nil when it did not parse.
    public var tree: MathTree?
    /// Files named by `img` tags (plots).
    public var imagePaths: [String]
    /// The `ppi` of images that say it (Macsima's 2× plots, wxMaxima's files), by path.
    public var imagePPI: [String: String] = [:]
    /// An animation's frame files (`slide`, from `with_slider` and
    /// `wxanimate`) and the element's attributes; nil when there is none.
    public var animation: (frames: [String], attributes: [String: String])?
    /// Tags the translator does not know; rendered as their text content.
    public var unknownTags: [String]
    /// The output as Maxima input (MaximaInputText), for copying.
    public var plainText: String
    /// False when the XML did not parse; `mathML` then holds the raw text.
    public var wellFormed: Bool

    /// The label as shown in the label column: `(%o3)/R/`.
    public var labelText: String? {
        label.map { "(\($0))" + (labelAnnotation ?? "") }
    }

    /// Splits a `lbl` element into its name and annotation. The glue writes
    /// `altCopy="%o2"` and `(%o2)/R/ ` as text; wxMaxima's saved files have
    /// `(%o2)/R/` and a tab in both.
    public static func parseLabel(altCopy: String?, text: String) -> (name: String, annotation: String?) {
        func split(_ s: String) -> (String, String?) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = trimmed.firstMatch(of: #/^(.*\))(/[A-Z]/)$/#) {
                return (String(m.output.1), String(m.output.2))
            }
            return (trimmed, nil)
        }
        let (fromText, annotation) = split(text)
        let (fromAlt, altAnnotation) = altCopy.map(split) ?? (fromText, nil)
        let name = fromAlt.trimmingCharacters(in: CharacterSet(charactersIn: "()").union(.whitespacesAndNewlines))
        return (name, annotation ?? altAnnotation)
    }
}

public enum MathMLTranslator {
    /// Elements deeper than this render as their text. Each level costs a few
    /// KB of stack (about 4.6 KB measured), so 400 levels stay well inside the
    /// main thread's 8 MB; translate on the main thread (TranslationCache does).
    public static let maxDepth = 400

    /// Every tag the translator handles. Anything else is "unknown".
    public static let knownTags: Set<String> = [
        "math", "mth", "mrow", "lbl", "mi", "mn", "mo", "st", "t", "fnm", "fn", "p", "q", "mfrac",
        "msup", "msub", "munder", "ie", "mmultiscripts", "mprescripts", "none", "tb", "mtr", "mtd",
        "sm", "in", "lm", "d", "at", "hl", "cj", "a", "g", "s", "h", "mspace", "img", "slide",
        // The names wxMaxima writes in .wxmx files for the same constructs.
        "r", "v", "n", "f", "e", "i", "limit", "editor", "line",
    ]

    public static func translate(_ xml: String) -> MathOutput {
        guard let root = MathXMLParser.parse(xml, numbered: true) else {
            let text = stripTags(xml)
            let math = "<math><mtext>\(escape(text))</mtext></math>"
            return MathOutput(label: nil, mathML: math, taggedMathML: math, imagePaths: [],
                              animation: nil, unknownTags: [], plainText: text, wellFormed: false)
        }
        var context = Context()
        let body = context.emit(root)
        let tagged = body.isEmpty ? "" : "<math display=\"block\">\(body)</math>"
        let plain = MaximaInputText.of(root, quoteStrings: context.label != nil).trimmingCharacters(in: .whitespaces)
        return MathOutput(label: context.label, labelAnnotation: context.labelAnnotation, mathML: untagged(tagged), taggedMathML: tagged, tree: MathTree(root),
                          imagePaths: context.imagePaths, imagePPI: context.imagePPI, animation: context.animation, unknownTags: context.unknown.sorted(),
                          plainText: plain, wellFormed: true)
    }

    /// Part of an output (a selection's node, MathTree) as MathML, untagged.
    public static func mathML(of node: MathNode) -> String {
        var context = Context()
        let body = context.emit(node)
        return body.isEmpty ? "" : "<math display=\"block\">\(untagged(body))</math>"
    }

    /// MathML without the `data-p` attributes `taggedMathML` has.
    static func untagged(_ mathML: String) -> String {
        mathML.replacing(#/ data-p="\d+"/#, with: "")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func stripTags(_ xml: String) -> String {
        var out = ""
        var inTag = false
        for c in xml {
            if c == "<" { inTag = true } else if c == ">" { inTag = false } else if !inTag { out.append(c) }
        }
        return out
    }
}

private struct Context {
    var depth = 0
    var label: String?
    var labelAnnotation: String?
    var imagePaths: [String] = []
    var imagePPI: [String: String] = [:]
    var animation: (frames: [String], attributes: [String: String])?
    var unknown: Set<String> = []

    mutating func emit(_ node: MathNode) -> String {
        guard case .element(let name, let attrs, let children) = node else {
            let text = node.textContent
            return text.trimmingCharacters(in: .whitespaces).isEmpty ? "" : Self.mtext(text)
        }
        depth += 1
        defer { depth -= 1 }
        if depth > MathMLTranslator.maxDepth { return Self.mtext(node.textContent) }
        // emit recurses up to maxDepth levels on the main thread's stack,
        // and a debug build reserves every case's temporaries in one frame
        // (an 18 KB frame overflowed 8 MB at 400 levels). So the cases live
        // in three functions of their own, and a level pays for one group.
        let out: String
        switch name {
        case "mrow", "r", "math", "mth", "d", "mtd", "hl", "cj", "a":
            out = emitRow(node, name, attrs, children)
        case "fn", "p", "q", "mfrac", "f", "msup", "e", "msub", "munder", "i", "ie", "mmultiscripts", "tb", "mtr", "sm", "in", "lm", "limit", "at":
            out = emitLayout(node, name, attrs, children)
        default:
            out = emitLeaf(node, name, attrs, children)
        }
        guard let number = attrs[MathXMLParser.numberAttribute], name != "h", name != "mspace" else { return out }
        return Self.tag(out, number)
    }

    /// Puts `data-p="number"` on the first element of `mathML`, unless a
    /// node inside already put its own there (a row of one child, a
    /// binomial's parens): the inner node then stands for both.
    @inline(never)
    static func tag(_ mathML: String, _ number: String) -> String {
        guard mathML.hasPrefix("<"),
              let end = mathML.firstIndex(where: { $0 == " " || $0 == ">" || $0 == "/" }) else { return mathML }
        if let close = mathML.firstIndex(of: ">"), mathML[..<close].contains("data-p=") { return mathML }
        var out = mathML
        out.insert(contentsOf: " data-p=\"\(number)\"", at: end)
        return out
    }

    @inline(never)
    mutating func emitRow(_ node: MathNode, _ name: String, _ attrs: [String: String], _ children: [MathNode]) -> String {
        switch name {
        case "mrow" where attrs["list"] == "true" || attrs["set"] == "true",
             "r" where attrs["list"] == "true" || attrs["set"] == "true":
            // List and set brackets arrive as <t listdelim="true">; size them like parens.
            let outer = fencesStretch
            fencesStretch = Self.isTall(node)
            defer { fencesStretch = outer }
            return row(children)
        case "math", "mth", "mrow", "r", "d":
            return row(children)
        case "mtd":
            // Table cells drop display style; wxMaxima shows full-size fractions in matrices.
            return "<mtd><mrow displaystyle=\"true\">\(row(children))</mrow></mtd>"
        case "hl":
            return box(attrs, row(children))
        case "cj":
            // WebKit draws mover accents (U+00AF, U+203E, U+0305) misplaced; menclose is clean.
            return "<menclose notation=\"top\">\(row(children))</menclose>"
        case "a":
            let tall = Self.isTall(node)
            return "<mrow>\(Self.fence("|", stretchy: tall))\(row(children))\(Self.fence("|", stretchy: tall))</mrow>"
        default:
            return unknownElement(node)
        }
    }

    @inline(never)
    mutating func emitLayout(_ node: MathNode, _ name: String, _ attrs: [String: String], _ children: [MathNode]) -> String {
        let kids = node.elementChildren
        switch name {
        case "fn":
            // The glue prints some names as bare text (return(x) is
            // <fn>return<mrow>...</mrow></fn>), which wxMaxima reads as a text cell.
            let content = children.filter { $0.name != nil || !$0.textContent.trimmingCharacters(in: .whitespaces).isEmpty }
            if case .text(let text)? = content.first {
                return "<mrow>\(identifier(text.trimmingCharacters(in: .whitespaces)))<mo>&#x2061;</mo>\(content.dropFirst().map { emit($0) }.joined())</mrow>"
            }
            guard let head = kids.first else { return row(children) }
            let name = head.name == "g" ? greek(head.textContent, asFunction: true) : emit(head)
            return "<mrow>\(name)<mo>&#x2061;</mo>\(kids.dropFirst().map { emit($0) }.joined())</mrow>"
        case "p" where kids.count == 1 && Self.isChoose(kids[0]):
            // A binomial draws its own parens (below).
            return emit(kids[0])
        case "p":
            // print="no" only drops the parens from text exports (wxMaxima's
            // ParenCell::ToString); they are always drawn.
            let tall = Self.isTall(node)
            return "<mrow>\(Self.fence("(", stretchy: tall))\(row(children))\(Self.fence(")", stretchy: tall))</mrow>"
        case "q":
            // The invisible strut gives every radical the same minimum height,
            // so √a clears the bar and √2·√π line up (WebKit sizes each
            // radical to its own content).
            return "<msqrt>\(Self.radicalStrut)\(row(children))</msqrt>"
        case "mfrac", "f":
            guard kids.count == 2 else { return unknownElement(node) }
            if attrs["line"] == "no" {
                // binomial(n, k). wxMaxima's saved files lose the <p> around it
                // (ParenCell::ToXML skips print="no" parens), so draw them here.
                return "<mrow><mo>(</mo><mfrac linethickness=\"0\">\(emit(kids[0]))\(emit(kids[1]))</mfrac><mo>)</mo></mrow>"
            }
            return "<mfrac>\(emit(kids[0]))\(emit(kids[1]))</mfrac>"
        case "msup", "e":
            guard kids.count == 2 else { return unknownElement(node) }
            var exponent = emit(kids[1])
            if attrs["mat"] == "true" { exponent = "<mrow><mo>&#x27E8;</mo>\(exponent)<mo>&#x27E9;</mo></mrow>" }
            return "<msup>\(emit(kids[0]))\(exponent)</msup>"
        case "msub":
            guard kids.count == 2 else { return unknownElement(node) }
            return "<msub>\(emit(kids[0]))\(emit(kids[1]))</msub>"
        case "munder", "i":
            guard kids.count == 2 else { return unknownElement(node) }
            // In wxMaxima's XML munder is always a subscript (its MathParser reads
            // munder and i as a SubCell): the glue prints h_asc, x[1], f_x(y),
            // pochhammer, P_n(x) and abbreviated derivatives this way, and .wxmx
            // files write subscripts as i. Limits come as lm, sums as sm.
            return "<msub>\(emit(kids[0]))\(emit(kids[1]))</msub>"
        case "ie" where kids.dropFirst().contains { $0.attribute("pos") != nil }:
            // Pre- and post-scripts as .wxmx files write them: children marked
            // pos="presub|presup|postsub|postsup" after the base.
            var part: [String: String] = [:]
            for kid in kids.dropFirst() {
                if let pos = kid.attribute("pos") { part[pos] = emit(kid) }
            }
            var out = "<mmultiscripts>" + emit(kids[0]) + (part["postsub"] ?? "<none/>") + (part["postsup"] ?? "<none/>")
            if part["presub"] != nil || part["presup"] != nil {
                out += "<mprescripts/>" + (part["presub"] ?? "<none/>") + (part["presup"] ?? "<none/>")
            }
            return out + "</mmultiscripts>"
        case "ie":
            guard kids.count == 3 else { return unknownElement(node) }
            return "<msubsup>\(emit(kids[0]))\(emit(kids[1]))\(emit(kids[2]))</msubsup>"
        case "mmultiscripts":
            return "<mmultiscripts>\(kids.map { emit($0) }.joined())</mmultiscripts>"
        case "tb":
            let rows = kids.map { emit($0) }.joined()
            // As wxMaxima's MatrCell: square for bracketParens (Maxima's default
            // lmxchar "["), angled, straight or none when asked, round otherwise.
            let (open, close): (String, String) =
                attrs["bracketParens"] == "true" ? ("[", "]")
                : attrs["angledParens"] == "true" ? ("&#x27E8;", "&#x27E9;")
                : attrs["straightParens"] == "true" ? ("|", "|")
                : attrs["noneParens"] == "true" ? ("", "")
                : ("(", ")")
            let fence = { (s: String) in s.isEmpty ? "" : "<mo>\(s)</mo>" }
            return "<mrow>\(fence(open))<mtable>\(rows)</mtable>\(fence(close))</mrow>"
        case "mtr":
            return "<mtr>\(kids.map { emit($0) }.joined())</mtr>"
        case "sm":
            guard kids.count == 3 else { return unknownElement(node) }
            let op = attrs["type"] == "prod" ? "&#x220F;" : "&#x2211;"
            return "<mrow><munderover><mo>\(op)</mo>\(emit(kids[0]))\(emit(kids[1]))</munderover>\(emit(kids[2]))</mrow>"
        case "in":
            if attrs["def"] == "false" {
                guard kids.count == 2 else { return unknownElement(node) }
                return "<mrow><mo>&#x222B;</mo>\(emit(kids[0]))<mspace width=\"0.2em\"/>\(emit(kids[1]))</mrow>"
            }
            guard kids.count == 4 else { return unknownElement(node) }
            return "<mrow><msubsup><mo>&#x222B;</mo>\(emit(kids[0]))\(emit(kids[1]))</msubsup>\(emit(kids[2]))<mspace width=\"0.2em\"/>\(emit(kids[3]))</mrow>"
        case "lm", "limit":
            guard kids.count == 3 else { return unknownElement(node) }
            return "<mrow><munder><mo>\(esc(kids[0].textContent))</mo>\(emit(kids[1]))</munder>\(emit(kids[2]))</mrow>"
        case "at":
            guard kids.count == 2 else { return unknownElement(node) }
            return "<msub><mrow>\(emit(kids[0]))<mo stretchy=\"true\">|</mo></mrow>\(emit(kids[1]))</msub>"
        default:
            return unknownElement(node)
        }
    }

    @inline(never)
    mutating func emitLeaf(_ node: MathNode, _ name: String, _ attrs: [String: String], _ children: [MathNode]) -> String {
        let kids = node.elementChildren
        switch name {
        case "editor":
            // A question's answer, inside an output in .wxmx files.
            let answer = kids.filter { $0.name == "line" }.map(\.textContent).joined(separator: " ")
            return answer.isEmpty ? "" : "<mspace width=\"0.5em\"/>" + Self.mtext(answer)
        case "line":
            return Self.mtext(node.textContent)
        case "lbl":
            (label, labelAnnotation) = MathOutput.parseLabel(altCopy: attrs["altCopy"], text: node.textContent)
            return ""
        case "mi", "v":
            return identifier(node.textContent)
        case "mn", "n":
            return "<mn>\(esc(node.textContent))</mn>"
        case "mo":
            return "<mo>\(esc(Self.operatorText(node.textContent)))</mo>"
        case "st":
            return Self.mtext(node.textContent)
        case "t":
            if attrs["listdelim"] == "true" { return Self.fence(node.textContent, stretchy: fencesStretch) }
            return Self.mtext(node.textContent)
        case "fnm":
            // wxMaxima's .wxmx files keep operators (+, −, =) as fnm too.
            let text = node.textContent
            if text.isEmpty { return "" }
            if text.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "%" }) {
                return "<mi>\(esc(text))</mi>"
            }
            return "<mo>\(esc(Self.operatorText(text)))</mo>"
        case "mprescripts":
            return "<mprescripts/>"
        case "none":
            return "<none/>"
        case "g":
            return greek(node.textContent, asFunction: false)
        case "s":
            return Self.special(node.textContent)
        case "h":
            return Self.thinSpace   // row() turns it into a dot between numbers
        case "mspace":
            return "<mspace width=\"0.4em\"/>"
        case "img":
            image(node)
            return ""
        case "slide":
            animation = Self.animation(node)
            return ""
        default:
            return unknownElement(node)
        }
    }


    /// An animation's frame files, separated by ";". with_slider_draw also
    /// lists its gnuplot sources and data there; only images are frames.
    /// Not inlined: emit() recurses up to maxDepth levels, so its stack
    /// frame must stay small.
    @inline(never)
    static func animation(_ node: MathNode) -> (frames: [String], attributes: [String: String]) {
        let frames = node.textContent.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { ["png", "jpg", "jpeg", "gif", "svg"].contains(URL(filePath: $0).pathExtension.lowercased()) }
        var a = node.attributes
        a["lisp"] = nil
        a[MathXMLParser.numberAttribute] = nil
        return (frames, a)
    }

    // Out of line: emit recurses up to the depth cap on the main thread's
    // stack, so its own frame must stay small (a larger one crashed a run).

    /// box(expr) draws a box; box(expr, highlight) colours instead (wxMaxima's
    /// ParseHighlightTag); box(expr, name) shows its name. wxMaxima draws it
    /// in a gap of the top edge; here it sits small above.
    @inline(never)
    func box(_ attrs: [String: String], _ content: String) -> String {
        guard let name = attrs["boxname"] else { return "<menclose notation=\"box\">\(content)</menclose>" }
        if name == "highlight" { return "<mstyle mathcolor=\"#d00\">\(content)</mstyle>" }
        let shown = name.count >= 2 && name.hasPrefix("\"") && name.hasSuffix("\"") ? String(name.dropFirst().dropLast()) : name
        return "<mover><menclose notation=\"box\">\(content)</menclose>"
            + "<mtext mathsize=\"70%\" mathcolor=\"#888\">\(MathMLTranslator.escape(shown))</mtext></mover>"
    }

    @inline(never)
    mutating func image(_ node: MathNode) {
        let path = node.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
        imagePaths.append(path)
        if let ppi = node.attributes["ppi"] { imagePPI[path] = ppi }
    }

    static let thinSpace = "<mspace width=\"0.17em\"/>"
    static let radicalStrut = "<mpadded width=\"0\"><mphantom><mo stretchy=\"false\">(</mo></mphantom></mpadded>"

    /// Whether list and set brackets in the current list may stretch.
    var fencesStretch = true

    /// A bracket. WebKit draws stretchy fences around short content raised
    /// above the baseline, so they stretch only around tall content.
    static func fence(_ text: String, stretchy: Bool) -> String {
        stretchy ? "<mo>\(MathMLTranslator.escape(text))</mo>"
            : "<mo stretchy=\"false\">\(MathMLTranslator.escape(text))</mo>"
    }

    /// A binomial: a fraction without its bar.
    static func isChoose(_ node: MathNode) -> Bool {
        (node.name == "mfrac" || node.name == "f") && node.attribute("line") == "no"
    }

    /// Content taller than a line of text: fractions, matrices, sums,
    /// integrals and limits, at any depth.
    static func isTall(_ node: MathNode) -> Bool {
        if let name = node.name, ["mfrac", "tb", "sm", "in", "lm", "at"].contains(name) { return true }
        return node.elementChildren.contains(where: isTall)
    }

    /// Children in an `mrow`. Hidden multiplication (`h`) is a thin space, as
    /// with wxMaxima's default "hide multiplication sign", except between two
    /// numbers (`1.5·10^-10`), where a space would read as one number, and
    /// after a differential `d`, where it is dropped.
    mutating func row(_ nodes: [MathNode]) -> String {
        let elements = nodes.filter { $0.name != nil || !$0.textContent.trimmingCharacters(in: .whitespaces).isEmpty }
        var parts: [String] = []
        for (i, node) in elements.enumerated() {
            // A differential binds to its variable: d x prints as dx (as the
            // integral's dx already does), while dx dy keeps its thin space.
            if node.name == "h", i > 0, elements[i - 1].name == "s",
               elements[i - 1].textContent == "d" {
                continue
            }
            if node.name == "h", i > 0, i + 1 < elements.count,
               Self.isNumber(elements[i - 1]), Self.isNumber(elements[i + 1]) {
                parts.append("<mo>&#x22C5;</mo>")
                continue
            }
            let part = emit(node)
            if !part.isEmpty { parts.append(part) }
        }
        if parts.isEmpty { return "" }
        return parts.count == 1 ? parts[0] : "<mrow>\(parts.joined())</mrow>"
    }

    /// A number, or a power of a number (`10^-10`).
    static func isNumber(_ node: MathNode) -> Bool {
        if node.name == "mn" { return true }
        if node.name == "msup", let base = node.elementChildren.first { return isNumber(base) }
        if node.name == "mrow", node.elementChildren.count == 1 { return isNumber(node.elementChildren[0]) }
        return false
    }

    mutating func unknownElement(_ node: MathNode) -> String {
        if let name = node.name { unknown.insert(name) }
        let text = node.textContent
        return text.isEmpty ? "" : "<mtext>\(esc(text))</mtext>"
    }

    /// `mi` holds names, but the glue also prints operators such as ` and `,
    /// ` . ` and `,` (inside `ie`) as `mi`.
    func identifier(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "" }
        let isName = trimmed == text && trimmed.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "%" || $0 == "?"
        }
        if isName { return "<mi>\(esc(trimmed))</mi>" }
        return "<mo>\(esc(Self.operatorText(trimmed)))</mo>"
    }

    func greek(_ raw: String, asFunction: Bool) -> String {
        // "%gamma" is Euler's constant, "gamma" the gamma function (wxMathML.lisp).
        if asFunction && raw == "gamma" { return "<mi mathvariant=\"normal\">&#x0393;</mi>" }
        let name = raw.hasPrefix("%") ? String(raw.dropFirst()) : raw
        guard let letter = Greek.letters[name] else { return "<mi>\(esc(raw))</mi>" }
        return "<mi>\(letter)</mi>"
    }

    static func special(_ raw: String) -> String {
        switch raw {
        case "%pi": "<mi>&#x03C0;</mi>"
        case "%e": "<mi mathvariant=\"normal\">e</mi>"
        case "%i": "<mi mathvariant=\"normal\">i</mi>"
        case "inf": "<mi mathvariant=\"normal\">&#x221E;</mi>"
        case "minf": "<mrow><mo>&#x2212;</mo><mi mathvariant=\"normal\">&#x221E;</mi></mrow>"
        case "d": "<mi mathvariant=\"normal\">d</mi>"
        default: "<mi>\(MathMLTranslator.escape(raw.hasPrefix("%") ? String(raw.dropFirst()) : raw))</mi>"
        }
    }

    /// MathML drops leading and trailing spaces in mtext ("Is " + y would
    /// read "Isy"); keep them as no-break spaces.
    static func mtext(_ text: String) -> String {
        var t = MathMLTranslator.escape(text)
        let lead = t.prefix { $0 == " " }.count
        let trail = t.reversed().prefix { $0 == " " }.count
        if lead == t.count { return lead == 0 ? "" : "<mspace width=\"\(Double(lead) * 0.25)em\"/>" }
        t = String(repeating: "&#xA0;", count: lead) + t.dropFirst(lead).dropLast(trail)
            + String(repeating: "&#xA0;", count: trail)
        return "<mtext>\(t)</mtext>"
    }

    static func operatorText(_ s: String) -> String {
        switch s {
        case "->": "\u{2192}"
        case "-": "\u{2212}"
        case "<=": "\u{2264}"
        case ">=": "\u{2265}"
        case "#": "\u{2260}"
        default: s
        }
    }

    func esc(_ s: String) -> String { MathMLTranslator.escape(s) }
}

extension MathMLTranslator {
    /// Content taller than a line of text (fractions, matrices, sums, ...).
    static func isTallNode(_ node: MathNode) -> Bool { Context.isTall(node) }
    /// A number, or a power of a number.
    static func isNumber(_ node: MathNode) -> Bool { Context.isNumber(node) }
}

enum Greek {
    static let letters: [String: String] = {
        let lower = ["alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "zeta": "ζ",
                     "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ",
                     "nu": "ν", "xi": "ξ", "omicron": "ο", "pi": "π", "rho": "ρ", "sigma": "σ",
                     "tau": "τ", "upsilon": "υ", "phi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω"]
        let upper = ["Alpha": "Α", "Beta": "Β", "Gamma": "Γ", "Delta": "Δ", "Epsilon": "Ε", "Zeta": "Ζ",
                     "Eta": "Η", "Theta": "Θ", "Iota": "Ι", "Kappa": "Κ", "Lambda": "Λ", "Mu": "Μ",
                     "Nu": "Ν", "Xi": "Ξ", "Omicron": "Ο", "Pi": "Π", "Rho": "Ρ", "Sigma": "Σ",
                     "Tau": "Τ", "Upsilon": "Υ", "Phi": "Φ", "Chi": "Χ", "Psi": "Ψ", "Omega": "Ω"]
        return lower.merging(upper) { a, _ in a }
    }()
}
