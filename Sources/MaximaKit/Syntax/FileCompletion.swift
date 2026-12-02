// SPDX-License-Identifier: GPL-2.0-or-later
//
// Which functions take file names, and what is offered for them, follows
// wxMaxima's Worksheet::Autocomplete and Autocomplete.cpp.

import Foundation

/// Completing file and package names inside strings: `load("dis`.
/// Offsets are UTF-16, as the text views count.
public enum FileCompletion {
    public enum Kind: Sendable, Equatable {
        /// `load`, `batchload`, `batch`: packages and Maxima files.
        case package
        /// `demo`.
        case demo
        /// Any other string.
        case any

        var extensions: Set<String>? {
            switch self {
            case .package: ["mac", "lisp", "wxm"]
            case .demo: ["dem", "demo"]
            case .any: nil
            }
        }
    }

    public struct Context: Equatable, Sendable {
        public var kind: Kind
        /// What an accepted name replaces, without the quotes.
        public var range: NSRange
        /// The part of the name before the caret.
        public var prefix: String
        /// A closing quote follows `range`.
        public var isClosed: Bool
    }

    /// The file name the caret is in, or nil outside strings.
    public static func context(in text: String, caret: Int) -> Context? {
        let tokens = MaximaTokenizer.tokenize(text)
        let ns = text as NSString
        guard let k = tokens.firstIndex(where: {
            $0.kind == .string && $0.range.lowerBound < caret && caret <= $0.range.upperBound
        }) else { return nil }
        let start = tokens[k].range.lowerBound + 1, end = tokens[k].range.upperBound
        let hasClosingQuote = end > start && ns.character(at: end - 1) == 34
            && !(end - 2 >= start && ns.character(at: end - 2) == 92)
        // After the closing quote.
        if hasClosingQuote, caret == end { return nil }
        let prefix = ns.substring(with: NSRange(location: start, length: caret - start))
        guard !prefix.contains(where: \.isNewline), !prefix.contains("\\") else { return nil }
        // A string still being typed runs on to the next quote in the cell:
        // what is after the caret is part of the name only if it looks like one.
        var stop = caret
        if hasClosingQuote {
            let rest = ns.substring(with: NSRange(location: caret, length: end - 1 - caret))
            if !rest.contains(where: { $0.isNewline || "();$,[]\\".contains($0) }) { stop = end - 1 }
        }
        let isClosed = hasClosingQuote && stop == end - 1
        return Context(kind: kind(of: function(around: k, in: tokens, ns)),
                       range: NSRange(location: start, length: stop - start), prefix: prefix, isClosed: isClosed)
    }

    private static func kind(of function: String?) -> Kind {
        switch function {
        case "load", "batchload", "batch": .package
        case "demo": .demo
        default: .any
        }
    }

    /// Functions whose first argument is a file name (wxMaxima's list).
    static let fileFunctions: Set<String> = [
        "load", "batchload", "batch", "demo", "opena", "opena_binary", "openr", "openr_binary", "openw", "openw_binary",
        "show_image", "read_array", "read_list", "read_matrix", "read_binary_array", "read_binary_list",
        "read_binary_matrix", "read_hashed_array", "read_nested_list",
    ]
    /// Placeholders of the templates that stand for a file name.
    static let filePlaceholders: Set<String> = ["<file_name>", "<filename>", "<file>", "<imagename>", "<path>",
                                                "<compiled_filename>", "<lisp_filename>"]

    /// Where a file name is wanted but no string has been opened: right
    /// after `load(`, or a selected `<file_name>`. The range the quotes replace.
    public static func missingString(in text: String, selection: NSRange) -> NSRange? {
        let ns = text as NSString
        if selection.length > 0 {
            return filePlaceholders.contains(ns.substring(with: selection))
                && MaximaCompletion.placeholders(in: text).contains(selection) ? selection : nil
        }
        let tokens = MaximaTokenizer.tokenize(text)
        guard let k = tokens.firstIndex(where: { $0.kind == .bracket && $0.range.upperBound == selection.location }), k > 0,
              ns.character(at: tokens[k].range.lowerBound) == 40, tokens[k - 1].kind == .identifier else { return nil }
        let name = NSRange(location: tokens[k - 1].range.lowerBound, length: tokens[k - 1].range.count)
        guard fileFunctions.contains(ns.substring(with: name)) else { return nil }
        // `load(|name)` or `load(|"x")`: something is there already.
        if selection.location < ns.length, !") \n;$".contains(ns.substring(with: NSRange(location: selection.location, length: 1))) { return nil }
        return selection
    }

    /// The name of the call whose arguments hold token `k`.
    private static func function(around k: Int, in tokens: [MaximaToken], _ ns: NSString) -> String? {
        func piece(_ t: MaximaToken) -> String { ns.substring(with: NSRange(location: t.range.lowerBound, length: t.range.count)) }
        var depth = 0
        for i in stride(from: k - 1, through: 0, by: -1) {
            if tokens[i].kind == .terminator { return nil }
            guard tokens[i].kind == .bracket else { continue }
            if ")]}".contains(piece(tokens[i])) { depth += 1; continue }
            if depth > 0 { depth -= 1; continue }
            return i > 0 && tokens[i - 1].kind == .identifier ? piece(tokens[i - 1]) : nil
        }
        return nil
    }

    /// The names that complete `context`: what is in the folder typed so far
    /// (relative to `base`), and Maxima's own `packages` or `demos`.
    /// Files next to the worksheet keep their extension: Maxima finds names
    /// without one only in its own folders.
    public static func items(for context: Context, base: URL, packages: [String], demos: [String]) -> [CompletionItem] {
        let slash = context.prefix.lastIndex(of: "/")
        let folder = slash.map { String(context.prefix[...$0]) } ?? ""
        let leaf = slash.map { String(context.prefix[context.prefix.index(after: $0)...]) } ?? context.prefix
        let directory = folder.hasPrefix("/") ? URL(filePath: folder) : folder.isEmpty ? base : base.appending(path: folder)

        var all: [(leaf: String, item: CompletionItem)] = []
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries {
            let name = entry.lastPathComponent
            guard !name.contains(where: { "\"\\".contains($0) || $0.isNewline }), leaf.hasPrefix(".") || !name.hasPrefix(".") else { continue }
            // Follows links to folders.
            let isFolder = (try? entry.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isFolder, let extensions = context.kind.extensions, !extensions.contains(entry.pathExtension.lowercased()) { continue }
            all.append((name, CompletionItem(name: folder + name + (isFolder ? "/" : ""), source: .file)))
        }
        if folder.isEmpty {
            let own = context.kind == .package ? packages : context.kind == .demo ? demos : []
            all += own.map { ($0, CompletionItem(name: $0, source: .package)) }
        }
        for caseSensitive in [true, false] {
            let found = all.filter { caseSensitive ? $0.leaf.hasPrefix(leaf) : $0.leaf.lowercased().hasPrefix(leaf.lowercased()) }
            if !found.isEmpty {
                return found.map(\.item).sorted { a, b in
                    let ea = a.name == context.prefix, eb = b.name == context.prefix
                    return ea != eb ? ea : a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
        }
        return []
    }

    /// The names `load` (or `demo`) finds under `folder`, subfolders
    /// included, without extension. Maxima's test files are left out.
    public static func names(under folder: String, kind: Kind) -> Set<String> {
        guard !folder.isEmpty, let extensions = kind.extensions,
              let files = FileManager.default.enumerator(at: URL(filePath: folder), includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles]) else { return [] }
        var names: Set<String> = []
        for case let file as URL in files where extensions.contains(file.pathExtension.lowercased()) {
            let name = file.deletingPathExtension().lastPathComponent
            if !name.hasPrefix("rtest"), !name.contains("\""), !name.contains("\\") { names.insert(name) }
        }
        return names
    }

    /// Maxima's folders, from the glue's `<variables>`.
    public struct Folders: Equatable, Sendable {
        public var share = "", demo = "", user = ""

        /// Nil when `content` doesn't name the share folder.
        public init?(variables content: String) {
            for match in content.matches(of: /<name>([^<]*)<\/name>\s*<value>([^<]*)<\/value>/) {
                let value = match.2.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                switch match.1 {
                case "*maxima-sharedir*": share = value
                case "*maxima-demodir*": demo = value
                case "maxima_userdir", "$maxima_userdir": user = value
                default: break
                }
            }
            if share.isEmpty { return nil }
        }
    }
}
