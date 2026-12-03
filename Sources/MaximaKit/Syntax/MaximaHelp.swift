// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// A page of Maxima's manual: what `macsima-help` (macsima.lisp) replies.
public struct HelpPage: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// `diff`, or `diff <1>` when the manual has several.
        public var name: String
        /// The manual section, `Functions and Variables for Integration`.
        public var section: String
        /// The text `describe` prints.
        public var text: String
    }

    public var topic: String
    public var entries: [Entry]
    /// Inexact matches: topics whose names contain this one.
    public var related: [String]
    /// Set when Maxima could not read its manual.
    public var error: String?

    public init(topic: String, entries: [Entry] = [], related: [String] = [], error: String? = nil) {
        self.topic = topic
        self.entries = entries
        self.related = related
        self.error = error
    }
}

/// A piece of a manual entry (`MaximaHelp.blocks`).
public enum HelpBlock: Equatable, Sendable {
    /// `Function: integrate`.
    case heading(String)
    /// `integrate (<expr>, <x>)`, one call form.
    case signature(String)
    /// A paragraph, or a list item (`bullet`), `level` steps in.
    case prose(String, level: Int, bullet: Bool)
    /// Lines kept as they are: examples, tables.
    case code(String)
}

public enum MaximaHelp {
    /// Parses the content of a `<macsima-help>` tag.
    public static func parse(_ content: String) -> HelpPage {
        func one(_ tag: String, in s: Substring) -> String? {
            guard let a = s.range(of: "<\(tag)>"), let b = s.range(of: "</\(tag)>", range: a.upperBound..<s.endIndex) else { return nil }
            return unescape(String(s[a.upperBound..<b.lowerBound]))
        }
        let all = Substring(content)
        var page = HelpPage(topic: one("topic", in: all) ?? "")
        for match in content.matches(of: /<entry>(.*?)<\/entry>/.dotMatchesNewlines()) {
            let body = match.1
            page.entries.append(HelpPage.Entry(name: one("name", in: body) ?? "", section: one("section", in: body) ?? "",
                                               text: one("text", in: body) ?? ""))
        }
        if let a = content.range(of: "<related>"), let b = content.range(of: "</related>") , a.upperBound <= b.lowerBound {
            page.related = content[a.upperBound..<b.lowerBound].matches(of: /<name>(.*?)<\/name>/).map { unescape(String($0.1)) }
        }
        page.error = one("error", in: all)
        return page
    }

    /// The topic for the caret: the name it is in or next to, else the
    /// operator there (`:=`, `''`), as wxMaxima's F1 takes the word under
    /// the caret. Nil in strings, comments and white space.
    public static func topic(in text: String, caret: Int) -> String? {
        let tokens = MaximaTokenizer.tokenize(text)
        let ns = text as NSString
        let near = tokens.filter { $0.range.lowerBound <= caret && caret <= $0.range.upperBound }
        let token = near.first { $0.kind == .identifier || $0.kind == .keyword }
            ?? near.first { $0.kind == .operator }
        guard let token else { return nil }
        let piece = ns.substring(with: NSRange(location: token.range.lowerBound, length: token.range.count))
        // A name with escapes (`a\-b`) is looked up without the backslashes.
        return piece.replacingOccurrences(of: "\\", with: "")
    }

    /// Functions that draw in the worksheet and have no entry in Maxima's
    /// manual, with the entry of the function they call. The first two groups
    /// are the glue's (wxMathML.lisp), the last is from Maxima's packages
    /// descriptive and drawdf. `contour_plot` and `implicit_plot` are obsolete
    /// and undocumented: they call `plot2d`.
    static let embeddedPlots = [
        "wxplot2d": "plot2d", "wxplot3d": "plot3d",
        "wxcontour_plot": "plot2d", "wximplicit_plot": "plot2d",
        "wxanimate": "plot2d", "with_slider": "plot2d",

        "wxdraw": "draw", "wxdraw2d": "draw2d", "wxdraw3d": "draw3d", "wxdraw_list": "draw",
        "wxanimate_draw": "draw2d", "wxanimate_draw3d": "draw3d",
        "with_slider_draw": "draw2d", "with_slider_draw2d": "draw2d", "with_slider_draw3d": "draw3d",
        "with_slider_draw_bare": "draw",

        "wxbarsplot": "barsplot", "wxboxplot": "boxplot", "wxhistogram": "histogram",
        "wxpiechart": "piechart", "wxscatterplot": "scatterplot", "wxstarplot": "starplot",
        "wxdrawdf": "drawdf",
    ]

    /// The manual's topic for a name: `plot2d` for `wxplot2d`, else the name itself.
    public static func manualTopic(for name: String) -> String {
        embeddedPlots[name] ?? name
    }

    public static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The names a page refers to, quoted the way the info manual quotes
    /// them (‘quad_qag’), as ranges in `text`.
    public static func references(in text: String) -> [(range: Range<String.Index>, name: String)] {
        text.matches(of: /‘([^’\n]+)’/).map { ($0.range, String($0.1)) }
    }

    /// A page's text in pieces a panel can lay out: the info manual's
    /// lines are filled to 72 columns, so prose is joined into paragraphs
    /// that wrap at any width, and the rest keeps its lines. Info's
    /// `*note name::` references become ‘name’.
    ///
    /// An entry's prose is indented by 5 columns and its examples by 10; a
    /// section's (`Nouns and Verbs`) by 0, with 3 on the first line of most
    /// paragraphs, and 5. A section can contain entries.
    public static func blocks(_ text: String) -> [HelpBlock] {
        let text = text.replacing(/\*[Nn]ote\s+([^:]+?)::/) { "‘" + $0.1.split(whereSeparator: \.isWhitespace).joined(separator: " ") + "’" }
        var blocks: [HelpBlock] = []
        var lines: [Substring] = []
        /// Where the prose starts.
        var margin = 5
        func flush() {
            defer { lines = [] }
            guard let first = lines.first else { return }
            if first.hasPrefix(" -- ") {
                margin = 5
                blocks.append(.heading(String(first.dropFirst(4))))
                blocks += lines.dropFirst().map { .signature($0.trimmingCharacters(in: .whitespaces)) }
                return
            }
            let start = indent(first)
            if start == 0 || (start == 3 && lines.dropFirst().allSatisfy { indent($0) == 0 || indent($0) >= 5 }) { margin = 0 }
            if start == 0, lines.count == 2, isUnderline(lines[1], of: first) {
                blocks.append(.heading(String(first)))
            } else {
                blocks += paragraph(lines, margin: margin) ?? [code(lines)]
            }
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }
            // A few entries follow the text above without a blank line.
            if line.prefixMatch(of: /\s-- [A-Z][A-Za-z ]*:\s/) != nil { flush() }
            lines.append(line)
        }
        flush()
        return blocks
    }

    private static func indent(_ line: Substring) -> Int { line.prefix { $0 == " " }.count }

    private static func code(_ lines: [Substring]) -> HelpBlock {
        let least = lines.map(indent).min() ?? 0
        return .code(lines.map { String($0.dropFirst(least)) }.joined(separator: "\n"))
    }

    /// The `=====` under a section's title.
    private static func isUnderline(_ line: Substring, of title: Substring) -> Bool {
        guard let mark = line.first, "*=-.".contains(mark) else { return false }
        return line.count == title.count && line.allSatisfy { $0 == mark }
    }

    /// Lines without a blank one between them: prose, list items, and the
    /// examples that follow either directly. Nil when they are an example
    /// or a table as a whole.
    private static func paragraph(_ lines: [Substring], margin: Int) -> [HelpBlock]? {
        var blocks: [HelpBlock] = []
        var prose: [String] = []
        var level = 0, bullet = false
        /// The column the lines of the current prose continue at.
        var column: Int?
        func endProse() {
            if !prose.isEmpty { blocks.append(.prose(prose.joined(separator: " "), level: level, bullet: bullet)) }
            prose = []
            column = nil
        }
        var k = 0
        while k < lines.count {
            let line = lines[k]
            let at = indent(line)
            let body = line.trimmingCharacters(in: .whitespaces)
            // A line of a session, a table or a menu. A sentence may go on
            // with a label: `(%o3) will not evaluate`.
            let verbatim = body.contains(/\S {3,}\S/) || body.hasPrefix("(%i") || (body.hasPrefix("(%") && at != column)
                || (body.hasPrefix("* ") && body.contains("::"))
            if !verbatim, body.hasPrefix("• ") {
                endProse()
                (prose, level, bullet, column) = ([String(body.dropFirst(2))], max(0, (at - margin) / 3), true, at + 2)
            } else if !verbatim, at > margin, let number = body.prefixMatch(of: /\d+\.\s/) {
                endProse()
                (prose, level, bullet, column) = ([body], max(1, (at - margin) / 3), false, at + number.0.count)
            } else if !verbatim, at == column {
                prose.append(body)
            } else if !verbatim, at == margin || (margin == 0 && at == 3) {
                endProse()
                (prose, level, bullet, column) = ([body], 0, false, margin)
            } else {
                // Indented further: what an item or an option goes on to
                // say, or an example, up to the next line of the prose.
                let end = lines[k...].firstIndex { indent($0) <= margin || (margin == 0 && indent($0) == 3) } ?? lines.count
                guard end > k else { return nil }
                let run = lines[k..<end]
                let describes = prose.count == 1 && prose[0].hasPrefix("‘") && prose[0].hasSuffix("’")
                if !verbatim, isProse(run, describes: describes) {
                    endProse()
                    blocks.append(.prose(run.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                                         level: max(1, (at - margin) / 5), bullet: false))
                } else {
                    guard k > 0, at >= margin + 5 else { return nil }
                    endProse()
                    // A list of options has its names at a column of its own.
                    if body.hasPrefix("‘"), body.hasSuffix("’"), let options = paragraph(Array(run), margin: at) {
                        blocks += options.map { block in
                            if case .prose(let text, let level, let bullet) = block { .prose(text, level: level + 1, bullet: bullet) } else { block }
                        }
                    } else {
                        blocks.append(code(Array(run)))
                    }
                }
                k = end
                continue
            }
            k += 1
        }
        endProse()
        return blocks
    }

    /// Whether indented lines read as sentences, not as an example: all at
    /// one column, mostly plain words, ending like a sentence. What
    /// `describes` the ‘option’ above it needs no such signs.
    private static func isProse(_ lines: ArraySlice<Substring>, describes: Bool) -> Bool {
        guard let first = lines.first, lines.allSatisfy({ indent($0) == indent(first) }) else { return false }
        let text = lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        if describes { return !text.contains("(%i") && !text.contains(/\S {3,}\S/) }
        guard let last = text.last, ".:,)".contains(last), !text.contains("(%"), !text.contains(":=") else { return false }
        let words = text.split(separator: " ")
        let plain = words.count { $0.wholeMatch(of: /[("‘]?[A-Za-z][a-z'-]*[)"’]?[.,:;]?/) != nil }
        return words.count >= 5 && plain * 10 >= words.count * 7
    }
}
