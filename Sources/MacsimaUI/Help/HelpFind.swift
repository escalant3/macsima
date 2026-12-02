// SPDX-License-Identifier: GPL-2.0-or-later

import AppKit
import MaximaKit
import SwiftUI

/// One block of a manual page with its text as the panel shows it (the
/// manual's ‘quotes’ gone), which is what Find searches.
struct HelpPiece: Equatable {
    let block: HelpBlock
    let text: AttributedString

    @MainActor init(_ block: HelpBlock, topic: String) {
        self.block = block
        switch block {
        case .heading(let text), .signature(let text), .code(let text): self.text = AttributedString(text)
        case .prose(let text, _, _): self.text = HelpPanel.linked(text, topic: topic)
        }
    }
}

/// Find in the manual panel's page.
@MainActor
@Observable
public final class HelpFind: FindFieldOwner {
    struct Match: Equatable {
        /// Which entry of the page, and which of its blocks.
        var entry: Int
        var block: Int
        var range: Range<AttributedString.Index>
    }

    public var query = "" { didSet { if query != oldValue { search() } } }
    /// The page's entries, in pieces.
    private(set) var pieces: [[HelpPiece]] = []
    private(set) var matches: [Match] = []
    /// The match shown, an index into `matches`.
    public private(set) var current: Int?
    /// Counts the requests to scroll to the current match: asking again for
    /// the same one scrolls back to it.
    private(set) var reveals = 0

    @ObservationIgnored weak var field: NSTextField?
    /// A view as large as the panel, to tell whether the focus is in it.
    @ObservationIgnored weak var area: NSView?
    /// Esc gives the focus back to the worksheet.
    @ObservationIgnored var onClose: (() -> Void)?

    init() {}

    public var matchCount: Int { matches.count }
    var status: String { FindController.status(query: query, current: current, count: matches.count) }

    /// The keyboard focus is in the panel: Cmd+F and Cmd+G are for the page.
    var hasFocus: Bool {
        guard let area, let window = area.window, let responder = window.firstResponder as? NSView, responder !== window.contentView else { return false }
        let rect = responder.convert(responder.bounds, to: nil)
        return area.convert(area.bounds, to: nil).contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    /// Puts the focus in the field; false when no page is shown.
    @discardableResult
    func focus() -> Bool {
        guard let field, let window = field.window else { return false }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        return true
    }

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    func close() {
        query = ""
        onClose?()
    }

    /// A new page: the old query goes.
    func show(_ page: HelpPage?) {
        pieces = page.map { page in
            page.entries.map { entry in MaximaHelp.blocks(entry.text).map { HelpPiece($0, topic: page.topic) } }
        } ?? []
        query = ""
        search()
    }

    private func search() {
        matches = []
        for (e, entry) in pieces.enumerated() {
            for (b, piece) in entry.enumerated() {
                matches += Self.ranges(of: query, in: piece.text).map { Match(entry: e, block: b, range: $0) }
            }
        }
        current = matches.isEmpty ? nil : 0
        if current != nil { reveals += 1 }
    }

    private func step(by delta: Int) {
        guard let current else { NSSound.beep(); return }
        self.current = (current + delta + matches.count) % matches.count
        reveals += 1
    }

    static func ranges(of query: String, in text: AttributedString) -> [Range<AttributedString.Index>] {
        guard !query.isEmpty else { return [] }
        var found: [Range<AttributedString.Index>] = []
        var rest = text.startIndex
        while rest < text.endIndex, let range = text[rest...].range(of: query, options: .caseInsensitive), !range.isEmpty {
            found.append(range)
            rest = range.upperBound
        }
        return found
    }

    /// A block's text with its matches marked, the current one more strongly.
    func marked(entry: Int, block: Int) -> AttributedString {
        var text = pieces[entry][block].text
        for (k, match) in matches.enumerated() where match.entry == entry && match.block == block {
            text[match.range].backgroundColor = k == current ? .orange.opacity(0.75) : .yellow.opacity(0.35)
        }
        return text
    }

    var currentMatch: Match? { current.map { matches[$0] } }

    /// Where a match sits in its block: the line and column (for code, whose
    /// lines don't wrap), and how far down it is, from 0 to 1.
    func place(of match: Match) -> (line: Int, column: Int, fraction: Double, lines: Int) {
        let text = pieces[match.entry][match.block].text
        let before = String(text[..<match.range.lowerBound].characters)
        let all = String(text.characters)
        let line = before.count { $0 == "\n" }
        let column = before.split(separator: "\n", omittingEmptySubsequences: false).last?.count ?? 0
        let lines = all.count { $0 == "\n" } + 1
        return (line, column, (Double(line) + 0.5) / Double(lines), lines)
    }
}

/// An empty view the size of the panel (`HelpFind.hasFocus`).
struct HelpArea: NSViewRepresentable {
    let find: HelpFind

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        find.area = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { find.area = view }
}

/// The row under the panel's search field.
struct HelpFindBar: View {
    let find: HelpFind

    var body: some View {
        HStack(spacing: 6) {
            FindField(find: find, placeholder: String(localized: "Find on this page", comment: "Manual panel: placeholder of the find field"),
                      identifier: "help-find")
            if !find.query.isEmpty {
                Text(find.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityIdentifier("help-find-status")
            }
            ControlGroup {
                Button("Previous", systemImage: "chevron.left") { find.previous() }
                    .help("Find Previous (⇧⌘G)")
                Button("Next", systemImage: "chevron.right") { find.next() }
                    .help("Find Next (⌘G)")
            }
            .fixedSize()
            .disabled(find.matches.isEmpty)
        }
        .controlSize(.small)
    }
}
