// SPDX-License-Identifier: GPL-2.0-or-later

import MaximaKit
import SwiftUI

/// The manual panel of one window: what `describe` would print, from this
/// window's Maxima (`MaximaSession.help`), with the manual's references as links.
@MainActor
@Observable
public final class HelpModel {
    /// The search field.
    public var query = ""
    public private(set) var page: HelpPage? { didSet { find.show(page) } }
    /// Find on this page.
    public let find = HelpFind()
    /// The topic asked for and not answered yet.
    public private(set) var pending: String?
    /// Earlier topics, for Back.
    public private(set) var history: [String] = []

    /// Asks this window's Maxima; false when it isn't running.
    @ObservationIgnored var ask: ((String) -> Bool)?
    /// Brings the panel into view.
    @ObservationIgnored var onShow: (() -> Void)?

    init() {}

    /// Shows the panel and looks `topic` up (`wxplot2d` as `plot2d`).
    public func lookUp(_ topic: String, remember: Bool = true) {
        let topic = MaximaHelp.manualTopic(for: topic.trimmingCharacters(in: .whitespacesAndNewlines))
        onShow?()
        guard !topic.isEmpty else { return }
        if remember, let current = page?.topic, current != topic { history.append(current) }
        query = topic
        pending = topic
        if ask?(topic) != true {
            pending = nil
            page = HelpPage(topic: topic, error: String(localized: "Maxima is not running."))
        }
    }

    public func back() {
        guard let topic = history.popLast() else { return }
        lookUp(topic, remember: false)
    }

    /// A `macsima-help` reply. Replies to topics asked before the latest are dropped.
    func received(_ reply: HelpPage) {
        guard reply.topic == pending else { return }
        pending = nil
        page = reply
    }
}

struct HelpPanel: View {
    @Bindable var help: HelpModel
    /// The window's Maxima is busy: a lookup waits until it is idle.
    let maximaBusy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button("Back", systemImage: "chevron.left") { help.back() }
                    .labelStyle(.iconOnly)
                    .disabled(help.history.isEmpty)
                    .help("Back")
                TextField("Maxima manual", text: $help.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { help.lookUp(help.query) }
                    .accessibilityIdentifier("help-search")
            }
            .padding(10)
            if help.pending == nil, help.page?.entries.isEmpty == false {
                HelpFindBar(find: help.find)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .id(help.page?.topic)
                .onChange(of: help.find.reveals) {
                    guard let match = help.find.currentMatch else { return }
                    let place = help.find.place(of: match)
                    // A long example may be taller than the panel: the match's
                    // own line goes into view, not the middle of the block.
                    let anchor = place.lines > 12 ? UnitPoint(x: 0, y: place.fraction) : .center
                    proxy.scrollTo(HelpEntryView.id(entry: match.entry, block: match.block), anchor: anchor)
                }
            }
        }
        .background(HelpArea(find: help.find))
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "macsima-help" else { return .systemAction }
            help.lookUp(url.absoluteString.dropFirst("macsima-help:".count).removingPercentEncoding ?? "")
            return .handled
        })
    }

    @ViewBuilder private var content: some View {
        if let pending = help.pending {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(maximaBusy ? "“\(pending)”: waiting until Maxima is idle…" : "Looking up “\(pending)”…")
                    .foregroundStyle(.secondary)
            }
        } else if let page = help.page {
            VStack(alignment: .leading, spacing: 16) {
                if let error = page.error {
                    Text(error).foregroundStyle(.secondary)
                } else if page.entries.isEmpty {
                    Text("No entry for “\(page.topic)” in the manual.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("help-none")
                }
                ForEach(Array(page.entries.enumerated()), id: \.offset) { e, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.section)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HelpEntryView(find: help.find, entry: e)
                            .accessibilityIdentifier("help-entry")
                    }
                }
                if !page.related.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(page.entries.isEmpty ? "Topics containing “\(page.topic)”" : "Related topics")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(Self.links(page.related))
                            .font(.callout)
                    }
                }
            }
        } else {
            Text("Press F1 in a code cell to look up the name at the caret, or search above.")
                .foregroundStyle(.secondary)
        }
    }

    /// The manual's ‘quoted’ code in monospace without the quotes; plain
    /// names among it, except the page's own topic, are links to their entries.
    static func linked(_ text: String, topic: String = "") -> AttributedString {
        var result = AttributedString()
        var rest = text.startIndex
        for reference in MaximaHelp.references(in: text) {
            result += AttributedString(text[rest..<reference.range.lowerBound])
            var code = AttributedString(reference.name)
            code.font = .system(.body, design: .monospaced)
            if reference.name != topic, reference.name.wholeMatch(of: /[%A-Za-z_][%A-Za-z_0-9]*/) != nil {
                code.link = url(reference.name)
            }
            result += code
            rest = reference.range.upperBound
        }
        result += AttributedString(text[rest...])
        return result
    }

    static func links(_ names: [String]) -> AttributedString {
        var result = AttributedString()
        for (k, name) in names.enumerated() {
            if k > 0 { result += AttributedString(", ") }
            var piece = AttributedString(name)
            piece.link = url(name)
            result += piece
        }
        return result
    }

    static func url(_ topic: String) -> URL? {
        URL(string: "macsima-help:" + (topic.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? topic))
    }
}

/// One manual entry: the heading and call forms, prose that wraps to the
/// panel, examples as they are printed.
struct HelpEntryView: View {
    let find: HelpFind
    let entry: Int

    static func id(entry: Int, block: Int) -> String { "help-\(entry)-\(block)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(find.pieces[entry].enumerated()), id: \.offset) { b, piece in
                view(for: piece.block, text: find.marked(entry: entry, block: b), index: b)
                    .id(Self.id(entry: entry, block: b))
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(for block: HelpBlock, text: AttributedString, index: Int) -> some View {
        switch block {
        case .heading:
            Text(text).font(.headline)
        case .signature:
            Text(text)
                .font(.system(.body, design: .monospaced))
                .padding(.leading, 12)
                .padding(.top, -4)
        case .prose(_, let level, let bullet):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if bullet { Text("•") }
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 14)
        case .code:
            HelpCodeView(find: find, text: text, entry: entry, block: index)
        }
    }
}

/// An example, its lines kept; Find scrolls it sideways to a match.
struct HelpCodeView: View {
    let find: HelpFind
    let text: AttributedString
    let entry: Int
    let block: Int
    @State private var position = ScrollPosition(edge: .leading)

    private static let columnWidth = ("0" as NSString)
        .size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .fixedSize()
                .padding(8)
        }
        .scrollPosition($position)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .onChange(of: find.reveals) {
            guard let match = find.currentMatch, match.entry == entry, match.block == block else { return }
            position.scrollTo(x: max(0, CGFloat(find.place(of: match).column) * Self.columnWidth - 120))
        }
    }
}
